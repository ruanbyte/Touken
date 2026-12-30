// Adapted from CodeBurn src/providers/{sqlite-session-parser,session-message}.ts
// (AgentSeal 2026, MIT). The SQLite connection only ever sees owned memory.
import Foundation
import SQLite3

public enum DatabaseImportError: Error { case active, unsupported, damaged, limit, wrongSource, noCursorUsage, noCopilotOutput }

public struct DatabaseImport: Sendable {
    public let report: ParseReport
    // Totals without per-message dates may span several days. They are
    // disclosure-only, never a second set of usage events.
    public let summarySessions: Int
    public let summaryTotal: Int
    public let summaryNet: Int?
}

extension Importer {
    private static let databaseLimit = 32 * 1024 * 1024

    public static func selectedDatabaseSnapshot(_ url: URL, provider: Provider) throws -> Data {
        if provider == .cursor, url.lastPathComponent == "globalStorage" {
            guard url.isFileURL, !url.pathComponents.contains("..") else { throw DatabaseImportError.wrongSource }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var remaining = 2 * CursorSnapshot.limit
            return try CursorSnapshot.read(url,remaining:&remaining)
        }
        let suffix = url.pathExtension.lowercased()
        let name = url.deletingPathExtension().lastPathComponent.lowercased()
        if provider == .antigravity {
            guard UUID(uuidString:name) != nil else { throw DatabaseImportError.wrongSource }
        } else if provider == .cursor || provider == .copilot {
            guard !name.hasPrefix("opencode"), !name.hasPrefix("kilo") else { throw DatabaseImportError.wrongSource }
        } else {
            guard provider == .kilo || provider == .opencode,
                  !(provider == .kilo ? name.hasPrefix("opencode") : name.hasPrefix("kilo"))
            else { throw DatabaseImportError.wrongSource }
        }
        guard ["db","sqlite","sqlite3"].contains(suffix) else { throw DatabaseImportError.unsupported }
        do { return try SelectedFile.read(url,extension:suffix,limit:databaseLimit) }
        catch LocalError.tooLarge { throw DatabaseImportError.limit }
    }

    public static func databaseSnapshot(_ bytes: Data, provider: Provider,
                                        policy: CollectionPolicy = CollectionPolicy(),
                                        conversationID: String? = nil, cursorWorkspaces:URL? = nil) throws -> DatabaseImport {
        guard !policy.paused else { throw LocalError.notPermitted }
        guard provider == .opencode || provider == .kilo || provider == .cursor || provider == .copilot ||
              (provider == .antigravity && UUID(uuidString:conversationID ?? "") != nil)
        else { throw DatabaseImportError.wrongSource }
        guard cursorWorkspaces == nil || provider == .cursor else { throw DatabaseImportError.wrongSource }
        let projects = try cursorWorkspaces.map { try CursorWorkspaces.read($0) }
        return try withSnapshot(bytes) { db in
            var reader = SnapshotReader(db:db,batch:ImportBatch(provider:provider,policy:policy))
            if provider == .antigravity, let conversationID {
                return try reader.antigravity(session:conversationID.lowercased())
            }
            if provider == .cursor { return try reader.cursor(projects:projects) }
            if provider == .copilot { return try reader.copilot() }
            return try reader.read(allowSummary:policy.gaps.isEmpty)
        }
    }

    static func cursorComposers(_ bytes:Data) throws -> Set<String> {
        try withSnapshot(bytes) { db in
            var reader = SnapshotReader(db:db,batch:ImportBatch(provider:.cursor))
            return try reader.composers()
        }
    }

    static func withSnapshot<T>(_ bytes:Data,_ read:(OpaquePointer) throws -> T) throws -> T {
        guard bytes.count <= databaseLimit else { throw DatabaseImportError.limit }
        guard bytes.count >= 100, bytes.prefix(16).elementsEqual("SQLite format 3\0".utf8)
        else { throw DatabaseImportError.unsupported }
        try Task.checkCancellation()
        let header = Array(bytes.prefix(100))
        // Do not silently ignore committed transactions in a sibling WAL.
        guard header[18] == 1, header[19] == 1 else { throw DatabaseImportError.active }
        let raw = Int(header[16])*256 + Int(header[17])
        let size = raw == 1 ? 65536 : raw
        let pages = header[28..<32].reduce(0) { $0 * 256 + Int($1) }
        guard (512...65536).contains(size), size.nonzeroBitCount == 1,
              pages * size == bytes.count, header[24..<28].elementsEqual(header[92..<96])
        else { throw DatabaseImportError.damaged }

        var buffer = bytes
        return try buffer.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            var connection: OpaquePointer?
            let status = sqlite3_open(":memory:",&connection)
            defer { sqlite3_close(connection) }
            guard status == SQLITE_OK, let db = connection else { throw DatabaseImportError.damaged }
            let n = Int64(raw.count)
            guard sqlite3_deserialize(db,"main",raw.bindMemory(to:UInt8.self).baseAddress,
                                      n,n,UInt32(SQLITE_DESERIALIZE_READONLY)) == SQLITE_OK,
                  sqlite3_exec(db,"PRAGMA trusted_schema=OFF; PRAGMA query_only=ON; PRAGMA temp_store=MEMORY; BEGIN",
                               nil,nil,nil) == SQLITE_OK else { throw DatabaseImportError.damaged }
            sqlite3_limit(db,SQLITE_LIMIT_ATTACHED,0)
            sqlite3_limit(db,SQLITE_LIMIT_LENGTH,4*1024*1024)
            sqlite3_limit(db,SQLITE_LIMIT_COLUMN,256)
            sqlite3_limit(db,SQLITE_LIMIT_EXPR_DEPTH,64)
            sqlite3_progress_handler(db,2000,{ _ in Task.isCancelled ? 1 : 0 },nil)
            // No views, virtual tables, extension calls, attachments or
            // executable text from the snapshot participate in a query.
            sqlite3_set_authorizer(db,{ _,action,_,_,_,_ in
                switch action {
                case SQLITE_SELECT, SQLITE_READ: return SQLITE_OK
                default: return SQLITE_DENY
                }
            },nil)
            return try read(db)
        }
    }
}

private struct SnapshotReader {
    let db: OpaquePointer
    var batch: ImportBatch
    private var summaries = [String:ImportCounts]()
    private var measured = Set<String>()
    private var remaining = 250_000

    init(db:OpaquePointer,batch:ImportBatch) { self.db = db; self.batch = batch }

    private func query(_ sql:String) throws -> OpaquePointer {
        var statement:OpaquePointer?
        let code = sqlite3_prepare_v3(db,sql,-1,UInt32(SQLITE_PREPARE_NO_VTAB),&statement,nil)
        if code == SQLITE_INTERRUPT { throw CancellationError() }
        guard code == SQLITE_OK, let statement else { throw DatabaseImportError.unsupported }
        return statement
    }
    private mutating func step(_ statement:OpaquePointer) throws -> Bool {
        try Task.checkCancellation()
        switch sqlite3_step(statement) {
        case SQLITE_DONE: return false
        case SQLITE_ROW:
            guard remaining > 0 else { throw DatabaseImportError.limit }
            remaining -= 1
            return true
        case SQLITE_INTERRUPT: throw CancellationError()
        case SQLITE_TOOBIG: throw DatabaseImportError.limit
        default: throw DatabaseImportError.damaged
        }
    }
    private func text(_ s:OpaquePointer,_ i:Int32,max:Int = 128) throws -> String {
        guard sqlite3_column_type(s,i) == SQLITE_TEXT,
              let ptr = sqlite3_column_text(s,i) else { throw ImportIssue.invalid }
        let count = Int(sqlite3_column_bytes(s,i))
        guard count > 0, count <= max, let value = String(bytes:UnsafeBufferPointer(start:ptr,count:count),encoding:.utf8),
              !value.utf8.contains(0) else { throw ImportIssue.invalid }
        return value
    }
    private func id(_ s:OpaquePointer,_ i:Int32) throws -> String {
        let value = try text(s,i)
        guard Provider.validTaskID(value) else { throw ImportIssue.invalid }
        return value
    }

    mutating func read(allowSummary:Bool) throws -> DatabaseImport {
        let tables = try query("SELECT name,type FROM main.sqlite_master WHERE name IN ('session','message','session_v2','session_message')")
        defer { sqlite3_finalize(tables) }
        var names = Set<String>()
        while try step(tables) {
            guard try text(tables,1) == "table" else { throw DatabaseImportError.unsupported }
            names.insert(try text(tables,0))
        }
        guard !names.isEmpty else { throw DatabaseImportError.unsupported }
        for (sessions,messages,v2) in [("session","message",false),("session_v2","session_message",true)] {
            guard names.contains(sessions) || names.contains(messages) else { continue }
            guard names.contains(sessions), names.contains(messages) else { throw DatabaseImportError.unsupported }
            let ids = try readSessions(sessions,allowSummary:allowSummary)
            try readMessages(messages,ids:ids,v2:v2)
        }
        return try result()
    }

    private func result() throws -> DatabaseImport {
        let extra = summaries.filter { !measured.contains($0.key) }
        let total = extra.values.reduce(0) { $0 + $1.total }
        let cached = extra.values.compactMap(\.cached)
        let net = cached.count == extra.count ? total - cached.reduce(0,+) : nil
        var report: ParseReport
        if batch.recordCount > 0 { report = try batch.finish() }
        else {
            report = ParseReport(skipped:batch.skipped,duplicates:batch.duplicates)
            report.issues = batch.issues
        }
        report.databaseSnapshot = batch.provider.usesExclusiveDatabaseDays
        return DatabaseImport(report:report,summarySessions:extra.count,summaryTotal:total,summaryNet:net)
    }

    // CodeBurn src/providers/cursor.ts BUBBLE_QUERY_BASE (MIT, © 2026 AgentSeal).
    // Read only bubble rows. No login, composer context meter or text estimates.
    mutating func composers() throws -> Set<String> {
        let schema = try query("SELECT type FROM main.sqlite_master WHERE name='ItemTable'")
        defer { sqlite3_finalize(schema) }
        guard try step(schema), try text(schema,0) == "table" else { throw DatabaseImportError.unsupported }
        // Both generations of Cursor use allComposers, under different keys.
        let rows = try query("SELECT value FROM main.ItemTable NOT INDEXED WHERE key COLLATE BINARY IN ('composer.composerData','composer.composerHeaders')")
        defer { sqlite3_finalize(rows) }
        var ids = Set<String>()
        while try step(rows) {
            guard [SQLITE_TEXT,SQLITE_BLOB].contains(sqlite3_column_type(rows,0)),
                  let raw = sqlite3_column_blob(rows,0) else { throw DatabaseImportError.damaged }
            let data = Data(bytes:raw,count:Int(sqlite3_column_bytes(rows,0)))
            guard let object = try JSONSerialization.jsonObject(with:data) as? ImportObject,
                  let composers = object["allComposers"] as? [ImportObject] else { throw DatabaseImportError.damaged }
            for item in composers {
                guard let id = item.field("composerId"), id.utf8.count <= 512 else { continue }
                ids.insert(id)
            }
        }
        return ids
    }

    mutating func cursor(projects:CursorWorkspaces?) throws -> DatabaseImport {
        let schema = try query("SELECT type FROM main.sqlite_master WHERE name='cursorDiskKV'")
        defer { sqlite3_finalize(schema) }
        guard try step(schema), try text(schema,0) == "table" else { throw DatabaseImportError.unsupported }
        let rows = try query("SELECT key,value FROM main.cursorDiskKV NOT INDEXED WHERE key COLLATE BINARY >= 'bubbleId:' AND key COLLATE BINARY < 'bubbleId;'")
        defer { sqlite3_finalize(rows) }
        while try step(rows) {
            do {
                let key = try text(rows,0,max:512)
                guard [SQLITE_TEXT,SQLITE_BLOB].contains(sqlite3_column_type(rows,1)),
                      let ptr = sqlite3_column_blob(rows,1) else { throw ImportIssue.invalid }
                let length = Int(sqlite3_column_bytes(rows,1))
                try autoreleasepool {
                    let bytes = Data(bytesNoCopy:UnsafeMutableRawPointer(mutating:ptr),count:length,deallocator:.none)
                    guard let fields = try JSONSerialization.jsonObject(with:bytes) as? ImportObject else { throw ImportIssue.invalid }
                    try batch.cursorBubble(key,fields,projects:projects)
                }
            } catch { batch.skip(.invalid) }
        }
        guard batch.recordCount > 0 || batch.skipped > 0 else { throw DatabaseImportError.noCursorUsage }
        return try result()
    }

    private func blob(_ row:OpaquePointer) throws -> [UInt8] {
        guard sqlite3_column_type(row,1) == SQLITE_BLOB, let raw = sqlite3_column_blob(row,1) else {
            throw ImportIssue.invalid
        }
        return Array(UnsafeRawBufferPointer(start:raw,count:Int(sqlite3_column_bytes(row,1))))
    }

    mutating func antigravity(session:String) throws -> DatabaseImport {
        let schema = try query("SELECT name,type FROM main.sqlite_master WHERE name IN ('gen_metadata','steps')")
        defer { sqlite3_finalize(schema) }
        var names = Set<String>()
        while try step(schema) {
            guard try text(schema,1) == "table" else { throw DatabaseImportError.unsupported }
            names.insert(try text(schema,0))
        }
        guard names.contains("gen_metadata") else { throw DatabaseImportError.unsupported }
        var dates = [Int:Date]()
        if names.contains("steps") {
            let steps = try query("SELECT idx,metadata FROM main.steps")
            defer { sqlite3_finalize(steps) }
            var seen = Set<Int>()
            while try step(steps) {
                let idx = Int(sqlite3_column_int64(steps,0))
                guard sqlite3_column_type(steps,0) == SQLITE_INTEGER, idx >= 0, seen.insert(idx).inserted
                else { throw DatabaseImportError.damaged }
                // A missing date only matters if a generation needs this step.
                dates[idx] = try? AntigravityGeneration.stepDate(blob(steps))
            }
        }
        let generations = try query("SELECT idx,data FROM main.gen_metadata")
        defer { sqlite3_finalize(generations) }
        while try step(generations) {
            do {
                let call = try AntigravityGeneration(blob(generations), steps:dates)
                batch.add(call.counts, date:call.date, key:["generation",call.response],
                          session:session, model:call.model)
                if call.missedRetry { batch.skip(.invalid) }
            } catch { batch.skip(.invalid) }
        }
        guard batch.recordCount > 0 || batch.skipped > 0 else { throw DatabaseImportError.unsupported }
        return try result()
    }

    // Only call with fixed table names. No titles, paths or messages are read.
    private func columns(in table:String) throws -> Set<String> {
        let info = try query("SELECT * FROM main.\(table) NOT INDEXED LIMIT 0")
        defer { sqlite3_finalize(info) }
        return Set((0..<sqlite3_column_count(info)).map { String(cString:sqlite3_column_name(info,$0)).lowercased() })
    }

    private mutating func readSessions(_ table:String, allowSummary:Bool) throws -> Set<String> {
        let columns = try columns(in:table)
        let counters = ["tokens_input","tokens_output","tokens_reasoning","tokens_cache_read","tokens_cache_write"]
        let projection = counters.map { columns.contains($0) ? $0 : "NULL" }.joined(separator:",")
        let s = try query("SELECT id,\(projection) FROM main.\(table) NOT INDEXED")
        defer { sqlite3_finalize(s) }
        var ids = Set<String>()
        while try step(s) {
            guard let session = try? id(s,0), ids.insert(session).inserted else { throw DatabaseImportError.damaged }
            // A newer table is authoritative for a migrated session's own
            // summary. An absent total is never a reason to invent a day.
            summaries[session] = nil
            guard (1...5).contains(where:{ sqlite3_column_type(s,Int32($0)) != SQLITE_NULL }) else { continue }
            if !allowSummary { batch.skip(.excluded); continue }
            func count(_ column:Int32) throws -> Int? {
                guard sqlite3_column_type(s,column) != SQLITE_NULL else { return nil }
                let value = Int(sqlite3_column_int64(s,column))
                guard sqlite3_column_type(s,column) == SQLITE_INTEGER,
                      (0...ImportCounts.limit).contains(value) else { throw ImportIssue.invalid }
                return value
            }
            do {
                guard let input = try count(1), let output = try count(2) else { throw ImportIssue.invalid }
                let answer = try output + (count(3) ?? 0)
                let read = try count(4), write = try count(5)
                let total = input + answer + (read ?? 0) + (write ?? 0)
                if total > 0 { summaries[session] = try ImportCounts(total,cached:read,written:write,output:answer) }
            } catch { batch.skip(.invalid) }
        }
        return ids
    }

    private mutating func readMessages(_ table:String, ids:Set<String>, v2:Bool) throws {
        // Flat scan: every row keeps its actual session, including children.
        // One shared ImportBatch reconciles migration copies across generations.
        let s = try query("SELECT session_id,id,time_created,data,\(v2 ? "type" : "NULL") FROM main.\(table) NOT INDEXED")
        defer { sqlite3_finalize(s) }
        while try step(s) {
            do {
                let session = try id(s,0), message = try id(s,1)
                guard ids.contains(session) else { throw ImportIssue.invalid }
                let type = v2 ? try text(s,4) : nil
                if let type, type != "assistant", type != "compaction" { continue }
                guard [SQLITE_TEXT,SQLITE_BLOB].contains(sqlite3_column_type(s,3)),
                      let data = sqlite3_column_blob(s,3) else { throw ImportIssue.invalid }
                let length = Int(sqlite3_column_bytes(s,3))
                try autoreleasepool {
                    let bytes = Data(bytesNoCopy:UnsafeMutableRawPointer(mutating:data),count:length,deallocator:.none)
                    guard var fields = try JSONSerialization.jsonObject(with:bytes) as? ImportObject else { throw ImportIssue.invalid }
                    if !v2, fields.field("role") == "user" { return }
                    if v2 {
                        fields["role"] = "assistant"
                        fields["modelID"] = fields.object("model")?.field("id")
                    }
                    guard fields.field("role") == "assistant" || fields.field("role") == "model" else { throw ImportIssue.invalid }
                    if fields.object("tokens") == nil && fields.object("usage") == nil {
                        if type != "compaction" { batch.skip(.invalid) }
                        return
                    }
                    measured.insert(session)
                    guard sqlite3_column_type(s,2) == SQLITE_INTEGER else { throw ImportIssue.invalid }
                    fields["time"] = ["created":sqlite3_column_int64(s,2)]
                    fields["sessionID"] = session
                    fields["id"] = message
                    try batch.openCodeMessage(fields)
                }
            } catch { batch.skip(.invalid) }
        }
    }
}

// Adapted from CodeBurn src/providers/copilot.ts SESSION_STORE_USAGE_SELECT
// (MIT, © 2026 AgentSeal). No prompt, tool output, shutdown rollup or pricing.
private extension SnapshotReader {
    mutating func copilot() throws -> DatabaseImport {
        let schema = try query("SELECT name,type FROM main.sqlite_master WHERE name IN ('assistant_usage_events','sessions')")
        defer { sqlite3_finalize(schema) }
        var names = Set<String>()
        while try step(schema) {
            guard try text(schema,1) == "table" else { throw DatabaseImportError.unsupported }
            names.insert(try text(schema,0))
        }
        guard names.contains("assistant_usage_events") else { throw DatabaseImportError.unsupported }
        // CodeBurn src/providers/copilot.ts supports several store generations.
        // We have no companion transcript to supply missing output counts.
        let fields = try columns(in:"assistant_usage_events")
        guard fields.isSuperset(of:["id","session_id","input_tokens","created_at"]) else {
            throw DatabaseImportError.unsupported
        }
        guard fields.contains("output_tokens") else { throw DatabaseImportError.noCopilotOutput }
        func optional(_ column:String) -> String { fields.contains(column) ? column : "NULL" }
        var projects = [String:String]()
        if names.contains("sessions") {
            let sessionFields = try columns(in:"sessions")
            let cwd = sessionFields.contains("cwd") ? "cwd" : "NULL"
            let repo = sessionFields.contains("repository") ? "repository" : "NULL"
            let sessions = try query("SELECT id,\(cwd),\(repo) FROM main.sessions NOT INDEXED")
            defer { sqlite3_finalize(sessions) }
            while try step(sessions) {
                guard let session = try? id(sessions,0) else { continue }
                if let project = (try? text(sessions,1,max:4096)) ?? (try? text(sessions,2,max:2048)) {
                    guard projects.updateValue(project,forKey:session) == nil else { throw DatabaseImportError.damaged }
                }
            }
        }
        let rows = try query("""
            SELECT id,session_id,\(optional("model")),input_tokens,output_tokens,
                   \(optional("cache_read_tokens")),\(optional("cache_write_tokens")),
                   \(optional("reasoning_tokens")),created_at FROM main.assistant_usage_events NOT INDEXED
            """)
        defer { sqlite3_finalize(rows) }
        while try step(rows) {
            do {
                guard sqlite3_column_type(rows,0) == SQLITE_INTEGER, sqlite3_column_int64(rows,0) > 0
                else { throw ImportIssue.invalid }
                let session = try id(rows,1)
                let rowID = String(sqlite3_column_int64(rows,0))
                let model = try? text(rows,2)
                func count(_ column:Int32) throws -> Int? {
                    if sqlite3_column_type(rows,column) == SQLITE_NULL { return nil }
                    let value = sqlite3_column_int64(rows,column)
                    guard sqlite3_column_type(rows,column) == SQLITE_INTEGER, value >= 0, value <= ImportCounts.limit
                    else { throw ImportIssue.invalid }
                    return Int(value)
                }
                let read = try count(5), write = try count(6), reasoning = try count(7)
                guard let input = try count(3), let output = try count(4),
                      (read ?? 0) + (write ?? 0) <= input, (reasoning ?? 0) <= output
                else { throw ImportIssue.invalid }
                let counts = try ImportCounts(input + output,cached:read,written:write,output:output)
                var time = try text(rows,8,max:35)
                // SQLite datetime('now') is UTC even without a suffix.
                if time.range(of:#"^\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}:\d{2}(\.\d{1,9})?\z"#,options:.regularExpression) != nil {
                    time = time.replacingOccurrences(of:" ",with:"T") + "Z"
                }
                let date = try ImportBatch.timestamp(time)
                // A rebuilt store can reuse an integer ID. A changed count at the same
                // instant stays a conflict, not a second billable request.
                batch.add(counts,date:date,key:[session,rowID,String(date.timeIntervalSince1970)],
                          session:session,project:projects[session],model:model)
            } catch { batch.skip(.invalid) }
        }
        return try result()
    }
}

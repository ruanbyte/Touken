// Adapted from CodeBurn src/providers/pi.ts (AgentSeal 2026, MIT, see LICENSE).
// Keep the shared Pi/OMP format and copy keys. Bind parent references exclusively
// to records in the caller's batch. Never pass a logged path to a file API.
import Foundation

struct PiFile {
    struct CopyKey: Hashable {
        let side: Bool
        let entry: String
        let date: Date
    }
    struct Call {
        let copy: CopyKey
        let response: String?
        let counts: ImportCounts
        let model: String?

        init?(_ event: ImportObject) throws {
            let side = event.field("type") == "model_usage"
            let message: ImportObject
            if side { message = event }
            else {
                guard event.field("type") == "message" else { return nil }
                guard let body = event.object("message") else { throw ImportIssue.invalid }
                guard body.field("role") == "assistant" else { return nil }
                message = body
            }
            guard let usage = message.object("usage") else { throw ImportIssue.invalid }
            try event.checkMeasured()
            try message.checkMeasured()
            try usage.checkMeasured()
            guard let input = try usage.countValue("input"), let output = try usage.countValue("output")
            else { throw ImportIssue.invalid }
            let read = try usage.countValue("cacheRead"), write = try usage.countValue("cacheWrite")
            if input == 0 && output == 0 {
                if (read ?? 0) + (write ?? 0) > 0 { throw ImportIssue.invalid }
                return nil
            }
            // No estimates or pricing fallback. Retain the measured subtotal
            // when a provider has omitted one or both cache components.
            let subtotal = input + output + (read ?? 0) + (write ?? 0)
            counts = try ImportCounts(subtotal, cached:read, written:write, output:output)
            let entry = try event.required("id")
            guard Provider.validTaskID(entry) else { throw ImportIssue.invalid }
            let date = try ImportBatch.timestamp(event.required("timestamp"))
            copy = CopyKey(side:side, entry:entry, date:date)
            response = side ? nil : message.field("responseId")
            if let response, response.utf8.count > 512 { throw ImportIssue.invalid }
            model = message.field("model").flatMap { ImportBatch.knownModels.contains($0) ? $0 : nil }
        }
    }

    let id: String
    let path: String?
    let parent: String?
    let project: String?
    let created: Date?
    let calls: [Call]
    let invalid: Int
    var count: Int { calls.count }

    init(_ data: Data, path: String?) throws {
        guard var text = String(data:data,encoding:.utf8) else { throw ImportIssue.invalid }
        if text.first == "\u{feff}" { text.removeFirst() }
        let rows = text.split(maxSplits:200_000,whereSeparator:{ $0 == "\n" || $0 == "\r\n" })
        guard rows.count <= 200_000 else { throw LocalError.tooLarge }
        var lines = rows.lazy.filter { !$0.allSatisfy(\.isWhitespace) }.makeIterator()
        func next() throws -> ImportObject {
            guard let line = lines.next() else { throw ImportIssue.invalid }
            return try ImportBatch.decode(String(line))
        }
        var header = try next()
        // OMP can reserve one fixed-width title slot before the session.
        if header.field("type") == "title" { header = try next() }
        guard header.field("type") == "session" else { throw ImportIssue.invalid }
        id = try header.required("id")
        guard Provider.validTaskID(id) else { throw ImportIssue.invalid }
        self.path = path
        if let marker = header["parentSession"], !(marker is NSNull) {
            let value = try header.required("parentSession")
            guard value.utf8.count <= 4096, !value.utf8.contains(0) else { throw ImportIssue.invalid }
            parent = value
        } else { parent = nil }
        project = header.field("cwd").flatMap {
            $0.hasPrefix("/") && $0.utf8.count <= 4096 && !$0.utf8.contains(0) ? $0 : nil
        }
        created = try header.field("timestamp").map(ImportBatch.timestamp)
        var parsed = [Call](), errors = 0, index = 0
        while let line = lines.next() {
            if index % 256 == 0 { try Task.checkCancellation() }
            index += 1
            guard let event = try? ImportBatch.decode(String(line)) else { errors += 1; continue }
            // Never attach the second session's records to the first owner.
            guard event.field("type") != "session" else { throw ImportIssue.invalid }
            do {
                if let call = try Call(event) { parsed.append(call) }
            } catch { errors += 1 }
        }
        calls = parsed
        invalid = errors
    }
}

extension Importer {
    public static func selectedPiSession(_ url: URL, provider: Provider, remaining: Int) throws -> Data {
        guard provider.usesPiSessions, !url.pathComponents.contains(provider == .pi ? ".omp" : ".pi")
        else { throw LocalError.invalid }
        return try SelectedFile.read(url, extension:"jsonl", limit:min(remaining,32*1024*1024))
    }

    public static func piSessions(_ inputs: [Data], provider: Provider, policy: CollectionPolicy,
                                  paths: [String]) throws -> ParseReport {
        guard !policy.paused else { throw LocalError.notPermitted }
        guard provider.usesPiSessions, !inputs.isEmpty, paths.isEmpty || paths.count == inputs.count
        else { throw ImportIssue.invalid }
        var batch = ImportBatch(provider:provider, policy:policy)
        var files = [PiFile]()
        for (i,bytes) in inputs.enumerated() {
            try Task.checkCancellation()
            do {
                let file = try autoreleasepool { try PiFile(bytes,path:paths.isEmpty ? nil : paths[i]) }
                files.append(file)
            } catch is CancellationError { throw CancellationError() }
            catch LocalError.tooLarge { batch.skip(.capacity) }
            catch { batch.skip(.invalid) }
        }
        try piFamily(files,batch:&batch)
        return try batch.finish()
    }

    static func piFamily(_ files: [PiFile], batch: inout ImportBatch) throws {
        guard batch.provider.usesPiSessions else { throw ImportIssue.invalid }
        var owners = [Data:Set<String>]()
        for file in files {
            if let path = file.path { owners[Data(path.utf8),default:[]].insert(file.id) }
        }
        func resolve(_ ref: String) -> String? {
            if ref.hasPrefix("/") {
                guard let matches = owners[Data(ref.utf8)], matches.count == 1 else { return nil }
                return matches.first
            }
            return batch.provider == .omp && Provider.validTaskID(ref) ? ref : nil
        }

        // Retain only each session's own lookup table, not a copy of the
        // entire parent history for every sibling. Bound cyclic/deep graphs.
        var pending = Dictionary(grouping:files, by:\.id)
        var chains = [String:[String]]()
        var evidence = [String:[PiFile.CopyKey:PiFile.Call]]()
        var responses = [String:Set<String>]()
        for _ in 0..<32 where !pending.isEmpty {
            try Task.checkCancellation()
            let ready = pending.keys.filter { id in
                guard let parent = pending[id]?.first?.parent else { return true }
                return resolve(parent).flatMap { chains[$0] } != nil
            }
            if ready.isEmpty { break }
            for id in ready.sorted() {
                guard let copies = pending.removeValue(forKey:id), let first = copies.first else { continue }
                let parent = first.parent.flatMap(resolve)
                guard copies.allSatisfy({ $0.parent.flatMap(resolve) == parent &&
                    ($0.parent == nil) == (first.parent == nil) }) else {
                    batch.skip(.ancestry,count:copies.count)
                    continue
                }
                let ancestors = parent.flatMap { chains[$0] } ?? []
                var valid = true
                for file in copies {
                    if file.invalid > 0 { batch.skip(.invalid,count:file.invalid); valid = false }
                    for (i,call) in file.calls.enumerated() {
                        if i % 256 == 0 { try Task.checkCancellation() }
                        let key = call.copy
                        if let old = ancestors.lazy.compactMap({ evidence[$0]?[key] }).first {
                            if old.counts == call.counts { batch.duplicates += 1 }
                            else { batch.skip(.conflict); valid = false }
                            continue
                        }
                        if let response = call.response, ancestors.contains(where:{ responses[$0]?.contains(response) == true }) {
                            batch.skip(.ancestry)
                            valid = false
                            continue
                        }
                        if parent != nil, file.created.map({ key.date >= $0 }) != true {
                            // Older records missing from a truncated parent
                            // cannot safely be claimed as this fork's work.
                            batch.skip(.ancestry)
                            valid = false
                            continue
                        }
                        if let prior = evidence[id]?[key], prior.response != call.response {
                            // A rewritten or missing response field must not
                            // mint another charge for the same transcript entry.
                            batch.skip(.conflict)
                            valid = false
                            continue
                        }
                        evidence[id,default:[:]][key] = call
                        if let response = call.response { responses[id,default:[]].insert(response) }
                        let kind = key.side ? "side" : (call.response == nil ? "entry" : "response")
                        batch.add(call.counts,date:key.date,key:[id,kind,call.response ?? key.entry],
                                  session:id, project:file.project, model:call.model)
                    }
                }
                if valid && !batch.disputedOwners.contains(batch.sessionAlias(id)) {
                    chains[id] = [id] + ancestors
                }
            }
        }
        if !pending.isEmpty { batch.skip(.ancestry,count:pending.values.reduce(0) { $0 + $1.count }) }
    }
}

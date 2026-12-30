import Foundation
import CryptoKit

/// A confirmed import owns its own set of entries. Rebuild the union on
/// change so that removing a batch never deletes another batch's charge.
public struct StatementArchive: Equatable, Sendable {
    public enum Issue: Error, Equatable, Sendable {
        case conflict, refund, workspaceSpelling, tooLarge, invalid, missing
    }

    public struct Batch: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let date: Date
        public let statement: StatementCSV
        public let editedIDs: Set<String>
        public var entries: Int { statement.rows.count }

        public static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.id == rhs.id && lhs.date == rhs.date && lhs.editedIDs == rhs.editedIDs && lhs.statement.rows == rhs.statement.rows
        }
    }

    /// The original entries remain in their respective batches. Only the
    /// posted entry is included in the combined budget while both exist.
    public struct Posting: Equatable, Sendable {
        public let pending, posted: StatementCSV.Row
    }

    static let byteLimit = 7 * 1024 * 1024
    static let batchLimit = 128
    static let entryLimit = 50_000
    public let batches: [Batch]
    public var count: Int { batches.count }
    public let statement: StatementCSV?
    public let postings: [Posting]

    public init() {
        batches = []
        statement = nil
        postings = []
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.batches == rhs.batches }

    /// Store only reviewed accounting fields in canonical column order.
    /// No original file name, line number, duplicate rows or raw source data.
    private struct Record: Codable {
        let id: UUID
        let date: Date
        let rows: [[String]]
        let editedCharges: [String]

        init(id: UUID, date: Date, statement: StatementCSV, editedCharges: [String]) {
            self.editedCharges = editedCharges.sorted()
            self.id = id
            self.date = date
            rows = statement.rows.map(Self.fields)
        }

        static func fields(_ row: StatementCSV.Row) -> [String] {
            [row.date,row.service,row.account,row.workspace,row.payer,row.currency,
             row.kind,row.id,row.amountText,row.status,row.refundOf]
        }

        init(_ batch: Batch) {
            let edited = batch.statement.rows.compactMap { row -> String? in
                let key = row.key(row.id)
                return row.kind != "refund" && batch.editedIDs.contains(key) ? key : nil
            }
            self.init(id:batch.id,date:batch.date,statement:batch.statement,editedCharges:edited)
        }

        func validated() throws -> Batch {
            guard (1...StatementCSV.rowLimit).contains(rows.count) else { throw Issue.tooLarge }
            guard date.timeIntervalSinceReferenceDate.isFinite else { throw Issue.invalid }
            var lines = [Substring(StatementCSV.header)]
            for fields in rows {
                guard fields.count == 11 else { throw Issue.invalid }
                // Every valid field excludes commas. Extra commas trigger
                // the existing exact field-count check in StatementCSV.
                lines.append(fields.joined(separator:",")[...])
            }
            // Canonical order also makes replay independent of file/row order.
            lines[1...].sort()
            let value = try StatementCSV(lines:lines)
            guard value.duplicates == 0 else { throw Issue.invalid }
            // Only charge corrections can be made directly. All of their
            // refunds inherit the same payer and the same provenance.
            var edited = Set(editedCharges)
            let charges = value.rows.filter { row in
                (row.kind == "api" || row.kind == "subscription") && row.payer != "unknown" &&
                edited.contains(row.key(row.id))
            }
            guard charges.count == editedCharges.count else { throw Issue.invalid }
            for row in value.rows where row.kind == "refund" && edited.contains(row.key(row.refundOf)) {
                edited.insert(row.key(row.id))
            }
            return Batch(id:id,date:date,statement:value,editedIDs:edited)
        }
    }

    private init(batches: [Batch], strictAppend: Bool = false) throws {
        guard batches.count <= Self.batchLimit,
              batches.reduce(0,{ $0 + $1.entries }) <= Self.entryLimit else { throw Issue.tooLarge }
        self.batches = batches
        if batches.isEmpty {
            statement = nil
            postings = []
        } else if batches.count == 1 {
            statement = batches[0].statement
            postings = []
        } else {
            // Validate each occurrence in import order, including entries
            // that a later posting will hide. Line numbers are batch-local.
            var latest: [String:StatementCSV.Row] = [:]
            var pairs: [Posting] = []
            for (index,batch) in batches.enumerated() {
                try Task.checkCancellation()
                for row in batch.statement.rows {
                    let key = row.key(row.id)
                    if let old = latest[key] {
                        guard old.amountText == row.amountText, old.currency == row.currency,
                              old.kind == row.kind, old.payer == row.payer, old.refundOf == row.refundOf
                        else { throw Issue.conflict }
                        if old.status == row.status {
                            guard old.date == row.date else { throw Issue.conflict }
                            continue
                        }
                        // Strict adds retain prior approved transitions, but
                        // a new one must go through the posting preview.
                        guard !(strictAppend && index == batches.count - 1),
                              old.status == "pending", row.status == "posted", old.date <= row.date
                        else { throw Issue.conflict }
                        pairs.append(Posting(pending:old,posted:row))
                    }
                    latest[key] = row
                }
            }
            postings = pairs
            var lines = [Substring(StatementCSV.header)]
            for batch in batches {
                for row in batch.statement.rows where latest[row.key(row.id)]?.status == row.status {
                    lines.append(Record.fields(row).joined(separator:",")[...])
                }
            }
            // Each input is independently valid. A conflict here is between
            // imports, and over-refunding includes pending refunds.
            do { statement = try StatementCSV(lines:lines) }
            catch StatementCSV.Issue.conflict { throw Issue.conflict }
            catch StatementCSV.Issue.invalid { throw Issue.refund }
        }
    }

    public func adding(_ statement: StatementCSV, at date: Date, edited: Set<Int> = []) throws -> Self {
        try appending(statement,at:date,edited:edited,allowPosting:false)
    }

    /// Preview the explicit transition from pending to posted. The caller
    /// must still confirm the change before committing this snapshot.
    public func posting(_ statement: StatementCSV, at date: Date, edited: Set<Int> = []) throws -> Self {
        try appending(statement,at:date,edited:edited,allowPosting:true)
    }

    private func appending(_ statement: StatementCSV, at date: Date, edited: Set<Int>, allowPosting: Bool) throws -> Self {
        // Review may have omitted some edited charges. Never persist them.
        let keys = statement.rows.filter { edited.contains($0.line) }.map { $0.key($0.id) }
        let batch = try Record(id:UUID(),date:date,statement:statement,editedCharges:keys).validated()
        if batches.contains(where:{ $0.statement.rows == batch.statement.rows }) { return self }
        let next = try Self(batches:batches + [batch],strictAppend:!allowPosting)
        // Old archives must still load and support undo even if two spellings
        // were accepted by a previous version.
        guard next.statement?.workspaceConflictLine == nil else { throw Issue.workspaceSpelling }
        _ = try next.encoded() // Reject before presenting an unsavable preview.
        return next
    }

    public func removing(_ id: UUID) throws -> Self {
        guard batches.contains(where:{ $0.id == id }) else { throw Issue.missing }
        return try Self(batches:batches.filter { $0.id != id })
    }

    private struct Payload: Codable {
        let version: Int
        let records: [Record]
    }

    func encoded() throws -> Data {
        guard count > 0 else { throw Issue.invalid }
        let records = batches.map(Record.init)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var data = try encoder.encode(Payload(version:postings.isEmpty ? 1 : 2,records:records))
        guard data.count + SHA256.byteCount <= Self.byteLimit else { throw Issue.tooLarge }
        // Check accidental corruption before decoding. The data is plaintext.
        data.append(contentsOf:SHA256.hash(data:data))
        return data
    }

    init(validating data: Data) throws {
        guard data.count <= Self.byteLimit else { throw Issue.tooLarge }
        let body = data.dropLast(SHA256.byteCount)
        guard !body.isEmpty, data.suffix(SHA256.byteCount).elementsEqual(SHA256.hash(data:body))
        else { throw Issue.invalid }
        do {
            let value = try JSONDecoder().decode(Payload.self,from:body)
            guard (1...2).contains(value.version), (1...Self.batchLimit).contains(value.records.count),
                  Set(value.records.map(\.id)).count == value.records.count,
                  value.records.reduce(0,{ $0 + $1.rows.count }) <= Self.entryLimit
            else { throw Issue.invalid }
            var loaded: [Batch] = []
            for record in value.records {
                try Task.checkCancellation()
                let batch = try record.validated()
                guard !loaded.contains(where:{ $0.statement.rows == batch.statement.rows })
                else { throw Issue.invalid }
                loaded.append(batch)
            }
            try self.init(batches:loaded)
            guard value.version == (postings.isEmpty ? 1 : 2) else { throw Issue.invalid }
        } catch is CancellationError { throw CancellationError() }
          catch { throw Issue.invalid }
    }
}

import Foundation

/// A single, user-selected statement. The format has no quoting, currency
/// conversion or inferred fields. Errors contain only a one-based line number.
public struct StatementCSV: Sendable {
    public static let header = "date,service,account,workspace,payer,currency,kind,id,amount,status,refundOf"
    static let byteLimit = 1_048_576
    static let rowLimit = 10_000

    public enum Issue: Error, Equatable, Sendable {
        case invalid(Int), conflict(Int), workspaceSpelling(Int), tooLarge
    }

    public struct Row: Sendable, Equatable {
        public let date, service, account, workspace, payer, currency, kind, id, status, refundOf: String
        public let cents, line: Int
        // Batch replay requires exact field equality, even for 10 vs 10.00.
        let amountText: String

        // Slashes cannot occur inside a validated alias.
        public func key(_ identifier: String) -> String {
            service + "/" + account + "/" + workspace + "/" + identifier
        }
    }

    public let rows: [Row]
    // OpenRouter activity identifies a UUID, but existing archive and budget
    // keys preserve spelling. Detect ambiguity without rewriting those keys.
    public var workspaceConflictLine:Int? {
        struct Identity:Hashable { let account:String; let workspace:UUID }
        var spellings = [Identity:String]()
        for row in rows where row.service.lowercased() == "openrouter" {
            guard let uuid = UUID(uuidString:row.workspace) else { continue }
            let key = Identity(account:row.account,workspace:uuid)
            let spelling = row.service + "/" + row.workspace
            if let previous = spellings[key], previous != spelling { return row.line }
            spellings[key] = spelling
        }
        return nil
    }
    public var duplicates: Int { repeatedLines.count }
    private(set) var repeatedLines: [(first:Int,repeated:Int)] = []

    public static func read(_ url: URL) throws -> Self {
        do {
            return try Self(data:SelectedFile.read(url,extension:"csv",limit:byteLimit))
        } catch LocalError.tooLarge {
            throw Issue.tooLarge
        }
    }

    public init(data: Data) throws {
        try self.init(lines:Self.lines(data))
    }

    static func lines(_ data:Data) throws -> [Substring] {
        try table(data).lines
    }

    /// Map by exact header names only. The public line numbers remain the
    /// original file's positions. Never guess an account, payer or amount.
    static func table(_ data:Data) throws -> (lines:[Substring],columns:[Int]) {
        guard data.count <= Self.byteLimit else { throw Issue.tooLarge }
        guard var text = String(data:data,encoding:.utf8) else { throw Issue.invalid(1) }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        text = text.replacingOccurrences(of:"\r\n",with:"\n")
        if text.last == "\n" { text.removeLast() }
        let lines = text.split(separator:"\n",maxSplits:Self.rowLimit + 1,omittingEmptySubsequences:false)
        guard lines.count <= Self.rowLimit + 1 else { throw Issue.tooLarge }
        guard let first = lines.first else { throw Issue.invalid(1) }
        let keys = header.split(separator:",")
        let fields = first.split(separator:",",maxSplits:keys.count,omittingEmptySubsequences:false)
        guard fields.count == keys.count, Set(fields) == Set(keys) else { throw Issue.invalid(1) }
        guard lines.count > 1 else { throw Issue.invalid(2) }
        let columns = keys.compactMap { fields.firstIndex(of:$0) }
        if first == Substring(header) { return (lines,columns) }
        var result = [Substring(header)]
        result.reserveCapacity(lines.count)
        for index in 1..<lines.count {
            if index.isMultiple(of:256) { try Task.checkCancellation() }
            let row = lines[index].split(separator:",",maxSplits:keys.count,omittingEmptySubsequences:false)
            guard row.count == keys.count else { throw Issue.invalid(index+1) }
            result.append(Substring(columns.map { row[$0] }.joined(separator:",")))
        }
        return (result,columns)
    }

    // The header and per-file bounds were checked before combining.
    init(lines:[Substring]) throws {
        var accepted: [Row] = []
        var indices: [String:Int] = [:]
        for i in 1..<lines.count {
            if i.isMultiple(of:256) { try Task.checkCancellation() }
            let row = try Self.parse(lines[i],line:i+1)
            let key = row.key(row.id)
            if let index = indices[key] {
                guard lines[accepted[index].line - 1] == lines[i] else { throw Issue.conflict(i+1) }
                repeatedLines.append((accepted[index].line,i+1))
                continue
            }
            indices[key] = accepted.count
            accepted.append(row)
        }

        // Check after deduplication. A charge may appear below its refund.
        // Pending refunds also reserve part of the refundable amount.
        var refunds: [Int:Int] = [:]
        for row in accepted where row.kind == "refund" {
            guard let index = indices[row.key(row.refundOf)] else { throw Issue.invalid(row.line) }
            let charge = accepted[index]
            guard charge.status == "posted", charge.kind == "api" || charge.kind == "subscription",
                  charge.payer != "unknown", charge.payer == row.payer, charge.currency == row.currency,
                  charge.date <= row.date else { throw Issue.invalid(row.line) }
            let refunded = refunds[index,default:0] + row.cents
            guard refunded <= charge.cents else { throw Issue.invalid(row.line) }
            refunds[index] = refunded
        }
        rows = accepted
    }

    /// Parse exactly in hundredths, including when used by the budget field.
    public static func amount(_ text: String) -> Int? {
        guard (1...12).contains(text.utf8.count) else { return nil }
        let parts = text.split(separator:".",omittingEmptySubsequences:false)
        guard (1...2).contains(parts.count), (1...9).contains(parts[0].utf8.count),
              let units = digits(parts[0]) else { return nil }
        if parts.count == 1 { return units * 100 }
        guard (1...2).contains(parts[1].utf8.count), let fraction = digits(parts[1]) else { return nil }
        return units * 100 + fraction * (parts[1].utf8.count == 1 ? 10 : 1)
    }

    private static func digits(_ text: Substring) -> Int? {
        guard text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int(text)
    }

    private static func validDate(_ text: String) -> Bool {
        guard text.utf8.count == 10 else { return false }
        let parts = text.split(separator:"-",omittingEmptySubsequences:false)
        guard parts.count == 3, parts[0].utf8.count == 4, parts[1].utf8.count == 2, parts[2].utf8.count == 2,
              let year = digits(parts[0]), (1970...2099).contains(year),
              let month = digits(parts[1]), (1...12).contains(month), let day = digits(parts[2]) else { return false }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let days = [31,leap ? 29 : 28,31,30,31,30,31,31,30,31,30,31]
        return (1...days[month-1]).contains(day)
    }

    private static func alias(_ text: String) -> Bool {
        (1...40).contains(text.utf8.count) && text.utf8.allSatisfy {
            switch $0 {
            case 48...57, 65...90, 97...122, 45, 95: return true
            default: return false
            }
        }
    }

    private static func parse(_ raw: Substring, line: Int) throws -> Row {
        let f = raw.split(separator:",",maxSplits:11,omittingEmptySubsequences:false).map(String.init)
        guard f.count == 11, validDate(f[0]), alias(f[1]), alias(f[2]), alias(f[3]),
              ["personal","company","unknown"].contains(f[4]),
              ["USD","EUR","CNY","GBP"].contains(f[5]),
              ["api","subscription","estimate","refund"].contains(f[6]), alias(f[7]),
              let cents = amount(f[8]), ["posted","pending"].contains(f[9]),
              f[6] == "refund" ? alias(f[10]) : f[10].isEmpty else { throw Issue.invalid(line) }
        return Row(date:f[0],service:f[1],account:f[2],workspace:f[3],payer:f[4],currency:f[5],
                   kind:f[6],id:f[7],status:f[9],refundOf:f[10],cents:cents,line:line,amountText:f[8])
    }
}

extension StatementCSV {
    /// Combined-ledger positions may differ from the original selection.
    /// Removing only a credit cannot orphan a refund or increase its total.
    public func skippingRefund(_ candidate:Row) throws -> Self {
        guard candidate.kind == "refund", let match = rows.first(where: {
            $0.key($0.id) == candidate.key(candidate.id) && $0.kind == "refund" &&
            $0.refundOf == candidate.refundOf && $0.date == candidate.date &&
            $0.currency == candidate.currency && $0.payer == candidate.payer &&
            $0.cents == candidate.cents && $0.status == candidate.status
        }) else { throw StatementReview.Issue.notCandidate }
        return Self(reviewing:self,omitting:[match.line])
    }

    init(reassigning source:Self,edits:[Int:String]) {
        repeatedLines = source.repeatedLines
        rows = source.rows.map { row in
            guard let payer = edits[row.line] else { return row }
            return Row(date:row.date,service:row.service,account:row.account,workspace:row.workspace,
                       payer:payer,currency:row.currency,kind:row.kind,id:row.id,status:row.status,
                       refundOf:row.refundOf,cents:row.cents,line:row.line,amountText:row.amountText)
        }
    }

    /// Derived only from a validated import. Keep original file line numbers.
    fileprivate init(reviewing source:Self, omitting lines:Set<Int>) {
        rows = source.rows.filter { !lines.contains($0.line) }
        repeatedLines = source.repeatedLines
    }
}

/// Similar entries are hints, never proof. Only explicit, reversible choices
/// can change this in-memory view of one import.
public struct StatementReview:Sendable {
    public struct Group:Sendable,Identifiable {
        public let rows:[StatementCSV.Row]
        public var id:Int { rows[0].line }
    }
    public enum Issue:Error { case notCandidate, lastEntry }

    private struct Match:Hashable {
        let date,service,account,workspace,currency,payer,kind,refundOf:String
        let cents:Int
        init(_ row:StatementCSV.Row) {
            date = row.date
            service = row.service
            account = row.account
            workspace = row.workspace
            currency = row.currency
            payer = row.payer
            kind = row.kind
            refundOf = row.refundOf
            cents = row.cents
        }
    }

    public struct Overlap:Sendable {
        public let saved:[StatementCSV.Row]
        public let incoming:[StatementCSV.Row]
    }

    /// Compare the two effective ledgers, after exact duplicates and posting
    /// updates have been resolved. Do not expand groups into a Cartesian product.
    public static func overlaps(before:StatementCSV?,after:StatementCSV?) -> [Overlap] {
        guard let after else { return [] }
        let original = Dictionary(uniqueKeysWithValues:(before?.rows ?? []).map { ($0.key($0.id),$0) })
        var saved:[Match:[StatementCSV.Row]] = [:], incoming:[Match:[StatementCSV.Row]] = [:]
        for row in after.rows where row.kind == "api" || row.kind == "subscription" || row.kind == "refund" {
            let key = Match(row)
            if let prior = original[row.key(row.id)], prior.status == row.status {
                saved[key,default:[]].append(row)
            } else {
                incoming[key,default:[]].append(row)
            }
        }
        var groups:[Overlap] = []
        for (key,rows) in incoming {
            // Charge lookalikes within a file already have their own trial
            // review. Only at save time can we compare all credits to a charge.
            if let old = saved[key] { groups.append(Overlap(saved:old,incoming:rows)) }
            else if key.kind == "refund", rows.count > 1 {
                groups.append(Overlap(saved:[],incoming:rows))
            }
        }
        return groups.sorted { $0.incoming[0].line < $1.incoming[0].line }
    }

    public let groups:[Group]
    private let source:StatementCSV
    private let groupIndex:[Int:Int]
    private let credits:[Int:[StatementCSV.Row]]
    public private(set) var excluded = Set<Int>()
    public private(set) var omitted = Set<Int>()
    private var removedCounts = [Int:Int]()

    public init(_ source:StatementCSV) {
        self.source = source
        let charges = source.rows.filter { $0.kind == "api" || $0.kind == "subscription" }
        let matches = Dictionary(grouping:charges,by:Match.init).values
            .filter { $0.count > 1 }.map(Group.init).sorted { $0.id < $1.id }
        groups = matches
        var index = [Int:Int](), owners = [String:Int](), refunds = [Int:[StatementCSV.Row]]()
        for (i,group) in matches.enumerated() {
            for row in group.rows {
                index[row.line] = i
                owners[row.key(row.id)] = row.line
            }
        }
        for row in source.rows where row.kind == "refund" {
            if let line = owners[row.key(row.refundOf)] { refunds[line,default:[]].append(row) }
        }
        groupIndex = index
        credits = refunds
    }

    public func refunds(for line:Int) -> [StatementCSV.Row] { credits[line] ?? [] }
    public var statement:StatementCSV {
        omitted.isEmpty ? source : StatementCSV(reviewing:source,omitting:omitted)
    }

    public func canToggle(line:Int) -> Bool {
        guard let i = groupIndex[line] else { return false }
        return excluded.contains(line) || groups[i].rows.count - (removedCounts[i] ?? 0) > 1
    }

    public mutating func toggle(line:Int) throws {
        guard let i = groupIndex[line] else { throw Issue.notCandidate }
        guard canToggle(line:line) else { throw Issue.lastEntry }
        if excluded.remove(line) != nil {
            removedCounts[i,default:0] -= 1
            omitted.remove(line)
            for refund in refunds(for:line) { omitted.remove(refund.line) }
        } else {
            removedCounts[i,default:0] += 1
            excluded.insert(line)
            omitted.insert(line)
            for refund in refunds(for:line) { omitted.insert(refund.line) }
        }
    }

    public mutating func restoreAll() {
        excluded.removeAll()
        omitted.removeAll()
        removedCounts.removeAll()
    }
}

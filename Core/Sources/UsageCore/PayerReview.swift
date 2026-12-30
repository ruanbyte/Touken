import Foundation

/// Edits are scoped to a single immutable import. Line identifiers are valid
/// only while that set of files and its order are unchanged.
public struct PayerReview:Sendable {
    public enum Issue:Error { case invalidAssignment }
    public let charges:[StatementCSV.Row]
    private let original:StatementCSV
    private let byLine:[Int:StatementCSV.Row]
    private let credits:[Int:[StatementCSV.Row]]
    private var assignments:[Int:String] = [:]

    public init(_ statement:StatementCSV) {
        original = statement
        charges = statement.rows.filter { $0.kind == "api" || $0.kind == "subscription" }
        byLine = Dictionary(uniqueKeysWithValues:charges.map { ($0.line,$0) })
        let owners = Dictionary(uniqueKeysWithValues:charges.map { ($0.key($0.id),$0.line) })
        var linked = [Int:[StatementCSV.Row]]()
        for row in statement.rows where row.kind == "refund" {
            if let line = owners[row.key(row.refundOf)] {
                linked[line,default:[]].append(row)
            }
        }
        credits = linked
    }

    public var changed:Set<Int> { Set(assignments.keys) }
    public var count:Int { assignments.count }
    public func payer(for row:StatementCSV.Row) -> String { assignments[row.line] ?? row.payer }
    public func refunds(for line:Int) -> [StatementCSV.Row] { credits[line] ?? [] }

    public mutating func assign(line:Int,payer:String) throws {
        guard let row = byLine[line], payer == "personal" || payer == "company" else {
            throw Issue.invalidAssignment
        }
        assignments[line] = payer == row.payer ? nil : payer
    }

    public mutating func restore(line:Int) { assignments[line] = nil }
    public mutating func restoreAll() { assignments.removeAll() }

    public var statement:StatementCSV {
        guard !assignments.isEmpty else { return original }
        var edits = assignments
        for (line,payer) in assignments {
            for credit in refunds(for:line) { edits[credit.line] = payer }
        }
        return StatementCSV(reassigning:original,edits:edits)
    }
}

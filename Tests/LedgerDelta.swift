import Foundation
import UsageCore

/// A fresh archive restore discards all in-memory acceleration. Its full
/// merge is the reference for the unchanged live reader and SQLite commits.
@main enum LedgerDelta {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let vault = try LocalVault(directory:root)
        var book = try vault.load()
        let now = Date(timeIntervalSince1970:1_800_000_000)
        func row(_ id:String, _ days:Int = 0, cached:Int? = nil, tokens:Int = 12) -> Usage {
            Usage(id:id,date:now.addingTimeInterval(Double(days)*86400),project:"test",session:"test",
                  total:tokens,cached:cached,output:2)
        }
        func commit() throws {
            try vault.save(book)
            let actual = try LocalVault(directory:root).load()
            let a = try actual.saved(), b = try book.saved()
            precondition(a == b)
            let disk = Dictionary(uniqueKeysWithValues:actual.previewRows.map { ($0.id,$0) })
            for entry in book.previewRows {
                precondition(disk[entry.id]?.intakeTiming == entry.intakeTiming)
                precondition(disk[entry.id]?.cacheRefined == entry.cacheRefined)
            }
        }
        func check(_ report:ParseReport) throws {
            var full = try Ledger.restore(book.saved())
            let expected = try full.mergeReporting(report,from:.codex,origin:.folder,now:now)
            let observed = try book.mergeReporting(report,from:.codex,origin:.folder,now:now)
            precondition(expected.change == observed.change && expected.last == observed.last)
            let a = try full.saved(), b = try book.saved()
            precondition(a == b)
            try commit()
        }
        try check(ParseReport(rows:[row("a")]))
        let branch = book
        try check(ParseReport(rows:[row("b",1)]))
        // An unrelated branch has the same prior count and timestamp. Using
        // its insert list against the vault would silently leave b in SQLite.
        book = branch
        try book.merge(ParseReport(rows:[row("c",-1)]),from:.codex,origin:.folder,now:now)
        try check(ParseReport(rows:[row("d",2)]))
        try check(ParseReport(rows:[row("e",-3),row("f",4)]))
        try check(ParseReport())
        try check(ParseReport(rows:[row("a",cached:2),row("g")]))
        try check(ParseReport(rows:[row("e",-3,tokens:17),row("h")]))
        try check(ParseReport(rows:[row("i")],conflicts:["f"]))
        try check(ParseReport(rows:[row("j")]))
        // Several reports may be merged before the next commit.
        try book.merge(ParseReport(rows:[row("k")]),from:.codex,origin:.folder,now:now)
        try check(ParseReport(rows:[row("l")]))
        try book.merge(ParseReport(rows:[row("m")]),from:.claude,origin:.folder,now:now)
        try check(ParseReport(rows:[row("n")]))
        try book.merge(ParseReport(rows:[row("o")]),from:.codex,origin:.folder,now:now)
        book.clear()
        try commit()
        print("PASS append, branching, range, replay, enrichment, withdrawal, mixed provider and clear")
    }
}

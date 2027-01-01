import Foundation
import UsageCore

@main enum MetadataDelta {
    static func report(_ session: Int, _ turn: Int) throws -> ParseReport {
        // Include punctuation resembling a JSON member, a non-ASCII project
        // and fractional timestamps. Only aliases should survive ingestion.
        let lines = [
            #"{"type":"session_meta","payload":{"id":"session-\#(session)","cwd":"/synthetic/项目/\"sessions\":{}"}}"#,
            #"{"type":"event_msg","timestamp":"2026-01-12T05:00:0\#(turn).001Z","payload":{"type":"task_started","turn_id":"t\#(turn)"}}"#,
            #"{"type":"token_usage_record","timestamp":"2026-01-12T05:00:0\#(turn).123Z","payload":{"turn_id":"t\#(turn)","response_id":"r\#(session)-\#(turn)","usage":{"input_tokens":100,"output_tokens":5}}}"#,
            #"{"type":"event_msg","timestamp":"2026-01-12T05:00:0\#(turn).999Z","payload":{"type":"task_complete","turn_id":"t\#(turn)"}}"#
        ]
        return try Importer.parse(Data(lines.joined(separator:"\n").utf8),provider:.codex)
    }

    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let vault = try LocalVault(directory:root)
        var book = try vault.load()
        func verify(_ count:Int) throws {
            // The backup writer does not use the SQLite encoding cache.
            let actual = try LocalVault(directory:root).load()
            let expected = try book.saved()
            let saved = try actual.saved()
            precondition(actual.count == count && saved == expected)
            precondition(!String(decoding:saved,as:UTF8.self).contains("synthetic"))
        }

        // Start with the ordinary synthesized encoding and reopen it.
        try book.merge(report(0,0),from:.codex)
        try vault.save(book)
        try verify(1)
        book = try vault.load()
        for session in 1..<48 { try book.merge(report(session,0),from:.codex) }
        precondition(book.taskSummaries().filter { !$0.turns.isEmpty }.count == 48)
        try vault.save(book)
        try verify(48)

        // Mutate one session, overflow its three-round limit and retain
        // unchanged neighbours. A later removal must also prune cached keys.
        for turn in 1...4 {
            try book.merge(report(0,turn),from:.codex)
            try vault.save(book)
            try verify(48+turn)
        }
        let target = book.taskSummaries().first { $0.turns.count == 3 }!
        book.remove(.session(target.id))
        try vault.erase(to:book)
        try verify(47)
        try book.merge(report(1,1),from:.codex)
        try vault.save(book)
        try verify(48)
        book.clear()
        try vault.erase(to:book)
        try verify(0)
        print("PASS metadata legacy, append, trim, removal, reset and archive parity")
    }
}

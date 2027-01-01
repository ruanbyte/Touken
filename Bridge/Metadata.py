"""Cache encoded Codex session objects inside one staged LocalVault writer."""
from pathlib import Path
import sys

engine = Path(sys.argv[1]).resolve(strict=True)
vault = engine / "LocalVault.swift"
activity = engine / "Activity.swift"
if not engine.name.startswith("engine.") or any(
        file.is_symlink() or file.stat().st_nlink != 1 for file in (vault, activity)):
    raise SystemExit("Expected private metadata sources")


def replace(text, old, new):
    if text.count(old) != 1:
        raise SystemExit("Recheck metadata integration: " + old[:80])
    return text.replace(old, new)


# Keep the original synthesized encoding for every other TurnBook field,
# including redactions whose order must survive old backup round trips.
mark = "    private(set) var sessions:[String:Session] = [:]"
tasks = replace(activity.read_text(), mark, mark + """
    var withoutSessions: Self {
        var copy = self
        copy.sessions = [:]
        return copy
    }""")

source = replace(vault.read_text(), "        let activity: TurnBook?", "        var activity: TurnBook?")
mark = "    private func saveMetadata(_ book:Ledger,pending:Int32) throws {"
source = replace(source, mark, r'''    // Only in-memory, typed values can supply reusable bytes. Even after a
    // rollback a cache hit requires equality of the complete session. Always
    // enumerate the new dictionary so erased/trimmed keys cannot reappear.
    private typealias EncodedSession = (value: TurnBook.Session, object: Data)
    private var encodedSessions = [String: EncodedSession]()

    private func encodeMetadata(_ metadata: Metadata) throws -> Data {
        let encoder = JSONEncoder()
        guard let activity = metadata.activity, activity.sessions.count >= 32,
              activity.sessions.values.allSatisfy({ $0.provider == .codex }) else {
            encodedSessions.removeAll()
            return try encoder.encode(metadata)
        }
        // JSONEncoder owns every key and value, including escaping. Insert
        // only members of complete one-entry objects into one empty object
        // produced by the same encoder. Never splice database or log bytes.
        var header = metadata
        header.activity = activity.withoutSessions
        let envelope = try encoder.encode(header)
        let marker = Data(#""sessions":{}"#.utf8)
        guard let slot = envelope.range(of: marker),
              envelope.range(of: marker, in: slot.upperBound..<envelope.endIndex) == nil else {
            encodedSessions.removeAll()
            return try encoder.encode(metadata)
        }
        let end = envelope.index(before: slot.upperBound)
        var result = Data(envelope[..<end])
        var current = [String: EncodedSession](minimumCapacity: activity.sessions.count)
        for (key, session) in activity.sessions {
            let member: EncodedSession
            if let saved = encodedSessions[key], saved.value == session {
                member = saved
            } else {
                let bytes = try encoder.encode([key: session])
                guard bytes.count > 2, bytes.first == 123, bytes.last == 125 else {
                    encodedSessions.removeAll()
                    return try encoder.encode(metadata)
                }
                member = (session, bytes)
            }
            if !current.isEmpty { result.append(44) }
            result.append(member.object.dropFirst().dropLast())
            current[key] = member
        }
        result.append(envelope[end...])
        encodedSessions = current
        return result
    }

''' + mark)
source = replace(source, '''        let encoder = JSONEncoder()
        try statement("UPDATE status SET revision=revision+1, pending=?1, metadata=?2")''',
                 '''        let bytes = try encodeMetadata(metadata)
        try statement("UPDATE status SET revision=revision+1, pending=?1, metadata=?2")''')
source = replace(source, "try bind(encoder.encode(metadata), to: s, at: 2)",
                 "try bind(bytes, to: s, at: 2)")
activity.write_text(tasks)
vault.write_text(source)

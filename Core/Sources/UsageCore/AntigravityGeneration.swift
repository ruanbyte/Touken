// Adapted from CodeBurn src/providers/antigravity.ts (MIT, © 2026 AgentSeal).
// Decode only the accounting fields of gen_metadata and the first step's time.
// No transcript, tool arguments, labels from placeholder enums or file dates.
import Foundation

private struct ProtoFields {
    enum Value { case number(UInt64), bytes(ArraySlice<UInt8>), fixed }
    private var values: [Int:[Value]] = [:]

    private static func varint(_ bytes: inout ArraySlice<UInt8>) throws -> UInt64 {
        var value: UInt64 = 0
        for shift in stride(from: 0, through: 63, by: 7) {
            guard let byte = bytes.popFirst(), shift < 63 || byte < 2 else { throw ImportIssue.invalid }
            value |= UInt64(byte & 127) << shift
            if byte < 128 { return value }
        }
        throw ImportIssue.invalid
    }

    init(_ data: ArraySlice<UInt8>) throws {
        var bytes = data
        var remaining = 4096
        while !bytes.isEmpty {
            let tag = try Self.varint(&bytes)
            guard tag >= 8, tag <= UInt32.max, remaining > 0 else { throw ImportIssue.invalid }
            remaining -= 1
            let value: Value
            switch tag & 7 {
            case 0: value = .number(try Self.varint(&bytes))
            case 2:
                let length = try Self.varint(&bytes)
                guard length <= bytes.count else { throw ImportIssue.invalid }
                value = .bytes(bytes.prefix(Int(length)))
                bytes = bytes.dropFirst(Int(length))
            case 1, 5:
                let length = tag & 7 == 1 ? 8 : 4
                guard bytes.count >= length else { throw ImportIssue.invalid }
                bytes = bytes.dropFirst(length)
                value = .fixed
            default: throw ImportIssue.invalid
            }
            values[Int(tag >> 3), default: []].append(value)
        }
    }

    func single(_ key: Int) throws -> Value? {
        guard let found = values[key] else { return nil }
        guard found.count == 1 else { throw ImportIssue.invalid }
        return found[0]
    }

    func submessage(_ key: Int) throws -> ProtoFields {
        guard case let .bytes(bytes) = try single(key) else { throw ImportIssue.invalid }
        return try ProtoFields(bytes)
    }

    func number(_ key: Int) throws -> Int? {
        guard let value = try single(key) else { return nil }
        guard case let .number(raw) = value, raw <= ImportCounts.limit else { throw ImportIssue.invalid }
        return Int(raw)
    }

    func text(_ key: Int) throws -> String? {
        guard let value = try single(key) else { return nil }
        guard case let .bytes(bytes) = value, (1...256).contains(bytes.count),
              let string = String(bytes: bytes, encoding: .utf8) else { throw ImportIssue.invalid }
        return string
    }

    func firstStep() throws -> Int? {
        guard case var .bytes(packed) = values[2]?.first, !packed.isEmpty else { return nil }
        return Int(exactly: try Self.varint(&packed))
    }

    func hasFailedAttempt() throws -> Bool {
        for case let .bytes(raw) in values[17] ?? [] {
            let retry = try ProtoFields(raw)
            if try retry.single(5) != nil { return true }
        }
        return false
    }

    func timestamp(_ key: Int) throws -> Date? {
        guard let value = try single(key) else { return nil }
        let interval: Double
        switch value {
        case .number(let raw):
            interval = Double(raw) / (raw >= 1_000_000_000_000 ? 1000 : 1)
        case .bytes(let bytes):
            if bytes.count <= 64, let text = String(bytes:bytes, encoding:.utf8), text.contains("T"),
               let parsed = try? ImportBatch.timestamp(text) { return parsed }
            let time = try ProtoFields(bytes)
            let nanos = try time.number(2) ?? 0
            guard let seconds = try time.number(1), nanos < 1_000_000_000 else { throw ImportIssue.invalid }
            interval = Double(seconds) + Double(nanos) / 1e9
        case .fixed: throw ImportIssue.invalid
        }
        guard interval >= 1_000_000_000, interval <= Date().timeIntervalSince1970 + 300 else { throw ImportIssue.invalid }
        return Date(timeIntervalSince1970: interval)
    }
}

struct AntigravityGeneration {
    let counts: ImportCounts
    let response: String
    let model: String?
    let date: Date
    let missedRetry: Bool

    static func stepDate(_ bytes: [UInt8]) throws -> Date? {
        try ProtoFields(bytes[...]).timestamp(1)
    }

    init(_ bytes: [UInt8], steps: [Int:Date]) throws {
        let root = try ProtoFields(bytes[...])
        let chat = try root.submessage(1)
        let usage = try chat.submessage(4)
        guard let id = try usage.text(11), id.utf8.allSatisfy({ (33...126).contains($0) }),
              let input = try usage.number(2), let output = try usage.number(3),
              input + output > 0 else { throw ImportIssue.invalid }
        let thinking = try usage.number(9), visible = try usage.number(10)
        let parts = (thinking ?? 0) + (visible ?? 0)
        guard parts <= output, thinking == nil || visible == nil || parts == output else { throw ImportIssue.invalid }
        // In this protobuf layout zero-valued cache counters are omitted.
        counts = try ImportCounts.disjoint(input: input, output: output, cached: usage.number(5) ?? 0,
                                           written: usage.number(4) ?? 0, total: nil)
        response = id
        model = try chat.text(21) ?? chat.text(19)
        missedRetry = try chat.hasFailedAttempt()
        if try chat.single(9) != nil, let created = try chat.submessage(9).timestamp(4) {
            date = created
        } else {
            guard let first = try root.firstStep(), let recorded = steps[first] else { throw ImportIssue.invalid }
            date = recorded
        }
    }
}

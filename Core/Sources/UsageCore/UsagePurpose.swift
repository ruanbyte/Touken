import Foundation

/// Purpose describes the local evidence. Even a known purpose says nothing
/// about the serving model. Ordinary sampling can also be auxiliary work.
public enum UsagePurpose: String, Codable, Hashable, Sendable {
    case unknown, title, compaction, review

    /// Distinct response candidates and confirmed pairs per file cursor.
    public static let candidateLimit = 32
    public static let pairLimit = 256
}

struct UsageAttribution: Codable, Hashable, Sendable {
    let binding: String
    let source: UsagePurpose

    // A contradictory claim must not be resurrected by replaying one copy.
    static let ambiguous = Self(binding:String(repeating:"0",count:64),source:.unknown)

    static func merge(_ a:Self?, _ b:Self?) -> Self? {
        guard let a else { return b }
        guard let b else { return a }
        guard a.binding == b.binding else { return .ambiguous }
        if a.source == b.source { return a }
        if a.source == .compaction || b.source == .compaction {
            return Self(binding:a.binding,source:.compaction)
        }
        return .ambiguous
    }
}

/// Keep negative evidence even for a lone usage, an orphan marker or a
/// malformed claim. Never rotate this filter: a forgotten occurrence could
/// turn a later duplicate into a seemingly unique pair. A false hit can
/// only withdraw a purpose, never establish one or remove measured tokens.
private struct RetiredResponses {
    // Small files allocate nothing until the first eviction. Switch from
    // sparse fingerprints to a fixed Bloom filter for long files.
    private var sparse = Set<UInt64>()
    private var words = [UInt64]()
    private let bitCount: Int

    init(bitCount: Int) {
        self.bitCount = bitCount
    }

    // The input is already a response digest. Use a stable fold, not
    // hashValue, so a cold replay tests the same three positions.
    private func fingerprint(_ id: String) -> UInt64 {
        id.utf8.reduce(0xcbf29ce484222325) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
    }

    private func bit(_ value: UInt64, _ shift: Int) -> Int {
        Int(truncatingIfNeeded: value >> shift) & (bitCount - 1)
    }

    func contains(_ id: String) -> Bool {
        if words.isEmpty && sparse.isEmpty { return false }
        let value = fingerprint(id)
        if words.isEmpty { return sparse.contains(value) }
        for shift in [0, 21, 42] {
            let i = bit(value, shift)
            if words[i >> 6] & (UInt64(1) << (i & 63)) == 0 { return false }
        }
        return true
    }

    private mutating func mark(_ value: UInt64) {
        for shift in [0, 21, 42] {
            let i = bit(value, shift)
            words[i >> 6] |= UInt64(1) << (i & 63)
        }
    }

    mutating func insert(_ id: String) {
        let value = fingerprint(id)
        if words.isEmpty {
            if sparse.count < bitCount / 256 {
                sparse.insert(value)
                return
            }
            words = Array(repeating: 0, count: bitCount / 64)
            for old in sparse { mark(old) }
            sparse.removeAll(keepingCapacity: false)
        }
        mark(value)
    }
}

/// In-memory correlation only. Each scanner cursor owns a separate bounded
/// window. Never retain the nested history, prompt or a raw identifier.
struct PurposeTracker {
    struct Proof: Equatable {
        let binding, measurement: String
    }
    private struct Slot {
        var usage: Proof?
        var marker: Proof?
        var disputed = false, repeatedReview = false
    }
    private var slots: [String:Slot] = [:]
    private var order: [String] = []
    // Switch after 8,192 retired usages. With three disjoint bit slices
    // a 256 KiB array keeps false rejections rare even at 50k responses.
    // The smaller orphan filter is allocated only for unmatched markers.
    // A marker without local usage must not revoke another file's evidence.
    private var retired = RetiredResponses(bitCount: 1 << 21)
    private var orphans = RetiredResponses(bitCount: 1 << 14)
    private var pairs = 0
    private mutating func confirm(binding:String) -> UsageAttribution {
        guard pairs < UsagePurpose.pairLimit else { return .ambiguous }
        pairs += 1
        return .init(binding:binding,source:.compaction)
    }

    private mutating func save(_ id:String,_ slot:Slot) {
        if slots[id] == nil {
            if order.count == UsagePurpose.candidateLimit {
                let evicted = order.removeFirst()
                if slots.removeValue(forKey: evicted)?.usage != nil {
                    retired.insert(evicted)
                } else {
                    orphans.insert(evicted)
                }
            }
            order.append(id)
        }
        slots[id] = slot
    }

    private var hasCompleteUsage = false

    // This row can be counted but lacks a complete owner/turn proof. Its
    // response ID still rules out a unique pair within this file. Do not
    // synthesize an attribution for a single legacy measurement.
    mutating func incompleteUsage(_ id:String) -> UsageAttribution? {
        let seen = hasCompleteUsage && (slots[id]?.usage != nil || retired.contains(id))
        slots[id]?.disputed = true
        retired.insert(id)
        return seen ? .ambiguous : nil
    }

    mutating func usage(_ id:String, _ proof:Proof, title:Bool, review:Bool = false) -> UsageAttribution {
        hasCompleteUsage = true
        if slots[id] == nil && (retired.contains(id) || orphans.contains(id)) { return .ambiguous }
        var slot = slots[id] ?? Slot()
        // Identical replays cannot invalidate the file's explicit reviewer
        // source. They still prevent pairing with a later compaction.
        if review, !slot.disputed, slot.usage == proof, slot.marker == nil {
            slot.repeatedReview = true
            save(id,slot)
            return .init(binding:proof.binding,source:.review)
        }
        if slot.usage != nil { slot.disputed = true }
        slot.usage = proof
        save(id,slot)
        guard !slot.disputed else { return .ambiguous }
        if let marker = slot.marker {
            return marker == proof ? confirm(binding:proof.binding) : .ambiguous
        }
        return .init(binding:proof.binding,source:review ? .review : title ? .title : .unknown)
    }

    mutating func marker(_ id:String,_ proof:Proof?) -> UsageAttribution? {
        // A late marker must also withdraw an earlier provisional title.
        if slots[id] == nil {
            if retired.contains(id) { return .ambiguous }
            if orphans.contains(id) { return nil }
        }
        var slot = slots[id] ?? Slot()
        if slot.repeatedReview || slot.marker != nil || proof == nil { slot.disputed = true }
        slot.marker = proof
        save(id,slot)
        guard let measured = slot.usage else { return nil }
        guard !slot.disputed, measured == proof else { return .ambiguous }
        return confirm(binding:measured.binding)
    }
}

import Foundation

/// Each UTC day holds a packed list
/// of original 32-byte SQLite primary keys. Absolute days cover local calendar
/// transitions, including 23/25 hour days and fractional UTC offsets.
struct HistoryIndex {
    var ids: [Int:Data] = [:]
    private(set) var projects: [String:Int] = [:]
    private(set) var providers: [Provider:Int] = [:]
    // A stored session alias has exactly ten hexadecimal digits. The first
    // byte selects a bin, leaving four bytes per occurrence. No truncation
    // or hash collisions, and an append copies only the changed bin.
    private var sessions = Array(repeating:[UInt32](),count:256)
    private static func sessionKey(_ alias:String) -> (bin:Int, tail:UInt32)? {
        guard alias.utf8.count == 12, alias.hasPrefix("S-"),
              let n = UInt64(alias.dropFirst(2),radix:16) else { return nil }
        return (Int(n >> 32),UInt32(truncatingIfNeeded:n))
    }
    func sessionCount(_ alias:String) -> Int {
        guard let key = Self.sessionKey(alias), Ledger.aliasOK(alias,"S") else { return 0 }
        return sessions[key.bin].reduce(0) { $0 + ($1 == key.tail ? 1 : 0) }
    }
    var latest: Date?
    var count = 0
    var activity = ActivityIndex()
    var loaded: Set<Int>

    // Optional projection, never used by backups or mutations. Dense day
    // arrays keep date navigation cheap without retaining full Entry objects.
    // Fall back to SQLite for high cardinality or a very large history.
    private struct Labels: Hashable {
        let provider: Provider
        let scope, project, session: String
        let model, series: String?
        let rejectedModel: Bool?
        let attribution: UsageAttribution?
        let intakeTiming: IntakeTiming
        let cacheRefined: Bool
    }
    // Every valid count fits in 40 bits. Group equal-width fields together
    // to avoid padding each counter, leaving Date at its original precision.
    struct Values {
        let date: Date
        private let totalLow, cachedLow, writtenLow, outputLow: UInt32
        private let totalHigh, cachedHigh, writtenHigh, outputHigh: UInt8
        private let labelIndex: UInt16

        init(_ row: Entry, labels: Int) throws {
            date = row.date
            guard let index = UInt16(exactly: labels) else { throw LocalError.invalid }
            labelIndex = index
            (totalLow, totalHigh) = try Self.split(row.total)
            (cachedLow, cachedHigh) = try Self.split(row.cached)
            (writtenLow, writtenHigh) = try Self.split(row.written)
            (outputLow, outputHigh) = try Self.split(row.output)
        }

        // The largest valid high byte is 232. Reserve 255 for unknown;
        // zero remains a measured zero, including for the three optional fields.
        private static func split(_ count: Int?) throws -> (UInt32, UInt8) {
            guard let count else { return (0, .max) }
            guard (0...ImportCounts.limit).contains(count),
                  let high = UInt8(exactly: count >> 32), high != .max else { throw LocalError.invalid }
            return (UInt32(truncatingIfNeeded: count), high)
        }
        private func join(_ low: UInt32, _ high: UInt8) -> Int {
            (Int(high) << 32) | Int(low)
        }
        var labels: Int { Int(labelIndex) }
        var total: Int { join(totalLow, totalHigh) }
        var cached: Int? { cachedHigh == .max ? nil : join(cachedLow, cachedHigh) }
        var written: Int? { writtenHigh == .max ? nil : join(writtenLow, writtenHigh) }
        var output: Int? { outputHigh == .max ? nil : join(outputLow, outputHigh) }
    }
    private var labels = [Labels]()
    private var positions = [Labels:Int]()
    private var values: [Int:[Values]]? = [:]
    var hasProjection: Bool { values != nil }
    init(loaded:Set<Int>) { self.loaded = loaded }

    func materialize(day:Int,into rows:inout [String:Entry]) throws -> Bool {
        try visit(day:day) { rows[$0.id] = $0 }
    }

    func visit(day:Int, consume:(Entry)->Void) throws -> Bool {
        guard let items = values?[day], let keys = ids[day] else { return false }
        guard items.count * 32 == keys.count else { throw LocalError.invalid }
        let hex = Array("0123456789abcdef".utf8)
        var bytes = [UInt8](repeating:0,count:64)
        try keys.withUnsafeBytes { (buffer:UnsafeRawBufferPointer) in
            for (i,value) in items.enumerated() {
                if i.isMultiple(of:512) { try Task.checkCancellation() }
                for j in 0..<32 {
                    let n = Int(buffer[i*32+j])
                    bytes[2*j] = hex[n >> 4]
                    bytes[2*j+1] = hex[n & 15]
                }
                let id = String(decoding:bytes,as:UTF8.self)
                let names = labels[value.labels]
                consume(Entry(id:id,provider:names.provider,scope:names.scope,project:names.project,
                    session:names.session,date:value.date,model:names.model,total:value.total,
                    cached:value.cached,written:value.written,output:value.output,cost:nil,series:names.series,
                    rejectedModel:names.rejectedModel,attribution:names.attribution,
                    intakeTiming:names.intakeTiming,cacheRefined:names.cacheRefined))
            }
        }
        return true
    }

    static func bucket(_ date:Date) -> Int { Int(floor(date.timeIntervalSince1970 / 86400)) }

    static func buckets(for day:Date,calendar:Calendar) throws -> Set<Int> {
        guard day.timeIntervalSinceReferenceDate.isFinite,
              let span = calendar.dateInterval(of:.day,for:day) else { throw LocalError.invalid }
        // End is exclusive, including when midnight is exactly a UTC boundary.
        return Set(bucket(span.start)...bucket(span.end.addingTimeInterval(-1)))
    }

    static func needed(day:Date, now:Date, calendar:Calendar) throws -> Set<Int> {
        let anchor = min(day,now)
        guard let start = calendar.date(byAdding:.day,value:-6,to:anchor),
              let end = calendar.dateInterval(of:.day,for:day)?.end,
              let today = calendar.dateInterval(of:.day,for:now) else { throw LocalError.invalid }
        let a = bucket(calendar.startOfDay(for:start)), b = bucket(end)
        guard b >= a, b-a <= 10 else { throw LocalError.invalid }
        return Set(a...b).union(bucket(today.start)...bucket(today.end))
    }

    mutating func add(_ row:Entry, digest:Data? = nil) throws {
        activity.add(row)
        let bucket = Self.bucket(row.date)
        ids[bucket,default:Data()].append(try digest ?? LocalVault.digest(row.id))
        projects[row.project,default:0] += 1
        providers[row.provider,default:0] += 1
        if let key = Self.sessionKey(row.session) { sessions[key.bin].append(key.tail) }
        latest = max(latest ?? row.date,row.date)
        count += 1
        guard values != nil else { return }
        let group = Labels(provider:row.provider,scope:row.scope,project:row.project,session:row.session,
                           model:row.model,series:row.series,rejectedModel:row.rejectedModel,attribution:row.attribution,
                           intakeTiming:row.intakeTiming,cacheRefined:row.cacheRefined)
        let position = positions[group] ?? labels.count
        guard count <= 100_000, position < 8192, ids.count <= 4096 else {
            values = nil
            labels = []
            positions = [:]
            return
        }
        if position == labels.count { positions[group] = position; labels.append(group) }
        values?[bucket,default:[]].append(try Values(row, labels:position))
    }
}

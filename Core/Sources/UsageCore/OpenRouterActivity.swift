import Foundation

/// A single /api/v1/activity?group_by=workspace response. Endpoint aggregates
/// cannot identify individual charges. Only daily counts leave this parser.
public struct OpenRouterActivity: Sendable, Equatable {
    public enum Issue: Error, Equatable {
        case invalid, tooLarge, duplicate, unscoped, noMatch, noDays, expired
    }
    public static let byteLimit = 2 * 1024 * 1024

    public struct Day: Identifiable, Sendable, Equatable {
        public let id: Date
        public fileprivate(set) var input = 0, output = 0, requests = 0
        public var total: Int { input + output }
    }

    public let days: [Day]
    public let ignoredRows, monthDays, workspaceCount: Int
    public let total, requests: Int

    private struct Bucket: Hashable {
        let workspace, endpoint: UUID
        let day: Date
        let model: String
    }

    private static let fields: Set<String> = [
        "workspace_id", "endpoint_id", "date", "model_permaslug", "model", "provider_name",
        "prompt_tokens", "completion_tokens", "requests", "cached_tokens", "reasoning_tokens",
        "usage", "byok_usage_inference"
    ]

    private static func date(_ text: String, calendar: Calendar) throws -> Date {
        let parts = text.split(separator:"-", omittingEmptySubsequences:false)
        guard text.utf8.count == 10, parts.map(\.count) == [4,2,2],
              parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let year = Int(parts[0]), (1970...2099).contains(year),
              let month = Int(parts[1]), let day = Int(parts[2]) else { throw Issue.invalid }
        let fields = DateComponents(year:year, month:month, day:day)
        guard fields.isValidDate(in:calendar), let value = calendar.date(from:fields) else { throw Issue.invalid }
        return value
    }

    // Activity exports may escape slashes in model names, or include
    // non-ASCII labels. Count members before Foundation coalesces equal keys.
    private static func object(_ data:Data) throws -> (root:[String:Any],fields:Int) {
        var quoted = false, escaped = false, depth = 0, fields = 0
        for byte in data {
            if escaped { escaped = false; continue }
            if quoted && byte == 92 { escaped = true; continue }
            if byte == 34 { quoted.toggle(); continue }
            if quoted { continue }
            switch byte {
            case 0: throw Issue.invalid
            case 123, 91: depth += 1
            case 125, 93: depth -= 1
            case 58: fields += 1
            default: break
            }
            guard (0...3).contains(depth) else { throw Issue.invalid }
        }
        guard !quoted, depth == 0, let root = try? JSONSerialization.jsonObject(with:data) as? [String:Any]
        else { throw Issue.invalid }
        return (root,fields)
    }

    public static func read(_ data: Data, workspace: UUID, month: String, now: Date) throws -> Self {
        try read(data, workspace:workspace, month:month, now:now, onlineWindow:nil)
    }

    /// The API can cover portions of two or even three statement months.
    /// Ask only if this statement overlaps at least one completed UTC day.
    static func onlineWindow(month:String, now:Date) throws -> Range<Date> {
        guard now.timeIntervalSince1970.isFinite, month.utf8.count == 7 else { throw Issue.invalid }
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT:0)!
        let start = try date(month + "-01", calendar:calendar)
        let today = calendar.startOfDay(for:now)
        guard let next = calendar.date(byAdding:.month,value:1,to:start),
              let earliest = calendar.date(byAdding:.day,value:-30,to:today) else { throw Issue.invalid }
        guard start < today, earliest < next else { throw Issue.noDays }
        return earliest..<today
    }

    static func read(_ data: Data, workspace: UUID, month: String, now: Date,
                     onlineWindow: Range<Date>?) throws -> Self {
        try Task.checkCancellation()
        guard data.count <= byteLimit else { throw Issue.tooLarge }
        guard now.timeIntervalSince1970.isFinite, month.utf8.count == 7,
              let object = try? Self.object(data), object.root.count == 1,
              let rows = object.root["data"] as? [[String:Any]] else { throw Issue.invalid }
        guard rows.count <= 10_000 else { throw Issue.tooLarge }
        // Flat rows: compare against the field count before Foundation collapses duplicate keys.
        guard rows.reduce(1, { $0 + $1.count }) == object.fields else { throw Issue.invalid }
        if onlineWindow != nil && rows.isEmpty { throw Issue.noDays }

        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT:0)!
        let start = try date(month + "-01", calendar:calendar)
        guard let next = calendar.date(byAdding:.month, value:1, to:start) else { throw Issue.invalid }
        let end = min(next, calendar.startOfDay(for:now))
        var workspaces = Set<UUID>(), seen = Set<Bucket>()
        var daily = [Date:Day]()
        var ignored = 0, total = 0, requests = 0
        for row in rows {
            try Task.checkCancellation()
            guard let scope = row["workspace_id"] as? String, !scope.isEmpty else { throw Issue.unscoped }
            guard row.keys.allSatisfy(fields.contains),
                  let owner = UUID(uuidString:scope),
                  let endpointID = row["endpoint_id"] as? String, let endpoint = UUID(uuidString:endpointID),
                  let stamp = row["date"] as? String, let slug = row["model_permaslug"] as? String,
                  ["model_permaslug","model","provider_name"].allSatisfy({ key in
                      guard let text = row[key] as? String else { return false }
                      return !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
                  }),
                  ["cached_tokens","reasoning_tokens"].allSatisfy({ key in
                      row[key] == nil || (try? row.integer(key)).map { $0 >= 0 } == true
                  }),
                  ["usage","byok_usage_inference"].allSatisfy({ key in
                      guard let value = row[key] else { return true }
                      guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID()
                      else { return false }
                      return number.doubleValue.isFinite
                  }),
                  let input = try? row.integer("prompt_tokens"), input >= 0,
                  let output = try? row.integer("completion_tokens"), output >= 0,
                  let calls = try? row.integer("requests"), calls >= 0
            else { throw Issue.invalid }
            let day = try date(stamp, calendar:calendar)
            // Files may intentionally contain several workspaces or older history.
            // A response to a scoped request must match in its entirety, even
            // for days that will not be displayed in the selected month.
            if let onlineWindow {
                guard owner == workspace else { throw Issue.noMatch }
                guard onlineWindow.contains(day) else { throw Issue.invalid }
            }
            let bucket = Bucket(workspace:owner, endpoint:endpoint, day:day, model:slug)
            guard seen.insert(bucket).inserted else { throw Issue.duplicate }
            workspaces.insert(owner)
            guard owner == workspace, day >= start, day < end else {
                ignored += 1
                continue
            }
            // All counters are nonnegative. Bounding the grand sums also bounds each day.
            guard input <= Int.max - total, output <= Int.max - total - input,
                  calls <= Int.max - requests else { throw Issue.invalid }
            total += input + output
            requests += calls
            var subtotal = daily[day] ?? Day(id:day)
            subtotal.input += input
            subtotal.output += output
            subtotal.requests += calls
            daily[day] = subtotal
        }
        try Task.checkCancellation()
        guard workspaces.contains(workspace) else { throw Issue.noMatch }
        guard !daily.isEmpty, let completed = calendar.dateComponents([.day], from:start, to:end).day
        else { throw Issue.noDays }
        return Self(days:daily.values.sorted { $0.id > $1.id }, ignoredRows:ignored, monthDays:completed,
                    workspaceCount:workspaces.count, total:total, requests:requests)
    }
}

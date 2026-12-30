// Antigravity projection adapted from CodeBurn AntigravitySubscriptionService.decodeAgyOutput.
// Copyright (c) 2026 AgentSeal, MIT. No subprocess, sign-in or network access.
import Foundation

/// A local observation is not evidence of the active user or workspace.
/// Never feed it into an account monitor, history or forecast.
public struct CLIQuotaReport: Sendable {
    public enum Issue: Error { case stale, invalid, unavailable, waiting }
    public struct Window: Sendable, Equatable {
        public let label:String
        public let remaining:Double
        public let reset:Date?
    }
    public let windows:[Window]
    public let expires:Date
    public let fileDate:Date?
    private let observed:Date
    public static let limit = 128 * 1024
    private typealias Object = [String:Any]

    public static func read(_ url:URL, provider:Provider, expected:FolderIdentity? = nil,
                            now:Date = Date()) throws -> (report:Self,identity:FolderIdentity) {
        guard [.antigravity,.claude].contains(provider),
              !["auth.json","oauth_creds.json","settings.json","credentials.json"].contains(url.lastPathComponent.lowercased()),
              let file = try? SelectedFile.contents(url,extension:"json",limit:limit,identify:true,expected:expected),
              let identity = file.identity else { throw Issue.unavailable }
        if provider == .claude, file.data.count < 128, let root = try? Self.object(file.data),
           root.count == 1,let limits = root["rate_limits"] as? [String:String],limits.count == 1,
           let marker = limits["_tc"],UUID(uuidString:marker) != nil { throw Issue.waiting }
        return (try Self(file.data,provider:provider,now:now,fileDate:file.modified),identity)
    }

    public init(_ data:Data,provider:Provider,now:Date = Date(),fileDate:Date? = nil) throws {
        let observed = fileDate ?? now
        guard observed <= now, now.timeIntervalSince(observed) < 300 else { throw Issue.stale }
        let root = try Self.object(data)
        let values:[Window]
        switch provider {
        case .antigravity: values = try Self.antigravity(root)
        case .claude: values = try Self.claude(root)
        default: throw Issue.invalid
        }
        guard !values.isEmpty, values.count <= 64,
              Set(values.map(\.label)).count == values.count else { throw Issue.invalid }
        let sorted = values.sorted { $0.remaining == $1.remaining ? $0.label < $1.label : $0.remaining < $1.remaining }
        guard let report = Self(sorted,observed:observed,fileDate:fileDate,at:now) else { throw Issue.stale }
        self = report
    }

    private init?(_ values:[Window],observed:Date,fileDate:Date?,at now:Date) {
        guard observed <= now, now < observed.addingTimeInterval(300) else { return nil }
        let active = values.filter { ($0.reset ?? .distantFuture) > now }
        guard !active.isEmpty else { return nil }
        self.observed = observed
        windows = active
        self.fileDate = fileDate
        expires = min(observed.addingTimeInterval(300),active.compactMap(\.reset).min() ?? .distantFuture)
    }

    /// Drop only reset windows. Neither a reset nor a redraw renews the observation.
    public func valid(at now:Date) -> Self? {
        guard now >= observed else { return nil }
        if now < expires { return self }
        return Self(windows,observed:observed,fileDate:fileDate,at:now)
    }

    private static func number(_ value:Any?,max:Double) throws -> Double {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              (0...max).contains(n.doubleValue) else { throw Issue.invalid }
        return n.doubleValue
    }

    private static func claude(_ root:Object) throws -> [Window] {
        // Only the projected status-line field, never a complete session payload.
        guard root.count == 1, let limits = root["rate_limits"] as? Object else { throw Issue.invalid }
        return try ["five_hour","seven_day"].compactMap { slot in
            guard let raw = limits[slot], !(raw is NSNull) else { return nil }
            guard let row = raw as? Object else { throw Issue.invalid }
            let used = try number(row["used_percentage"],max:100)
            let epoch = try number(row["resets_at"],max:253402300799)
            guard epoch.rounded() == epoch else { throw Issue.invalid }
            return Window(label:slot,remaining:(100-used)/100,reset:Date(timeIntervalSince1970:epoch))
        }
    }

    private static func antigravity(_ root:Object) throws -> [Window] {
        guard let command = root["command"] as? Object, let data = command["data"] as? Object,
              let groups = data["groups"] as? [Object], groups.count <= 64 else { throw Issue.invalid }
        var values = [Window]()
        let iso = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        for group in groups {
            guard let buckets = group["buckets"] as? [Object], buckets.count <= 64 else { throw Issue.invalid }
            for bucket in buckets {
                // Count-only quotas cannot be converted to a percentage.
                guard let raw = bucket["remaining_fraction"] else { continue }
                let fraction = try number(raw,max:1)
                let parts = [group["name"],bucket["name"]].compactMap { ($0 as? String)?.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty }
                let label = parts.joined(separator:" · ")
                let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn:" ·-–—+_./:()[]%"))
                guard !label.isEmpty, label.utf8.count <= 120,
                      label.unicodeScalars.allSatisfy(allowed.contains) else { throw Issue.invalid }
                var reset:Date?
                if let raw = bucket["reset_time"], !(raw is NSNull) {
                    guard let text = raw as? String, text.count <= 40,
                          let time = fractional.date(from:text) ?? iso.date(from:text) else { throw Issue.invalid }
                    reset = time
                }
                values.append(Window(label:label,remaining:fraction,reset:reset))
            }
        }
        return values
    }

    private static func object(_ data:Data) throws -> Object {
        // CLI output may contain escaped text or localized names. Count keys
        // before JSONSerialization merges duplicates, even in nested arrays.
        guard data.count <= limit, !data.contains(0) else { throw Issue.invalid }
        var fields = 0, depth = 0, quoted = false, escaped = false
        for c in data {
            if escaped { escaped = false; continue }
            if quoted && c == 92 { escaped = true; continue }
            if c == 34 { quoted.toggle(); continue }
            if quoted { continue }
            if c == 58 { fields += 1 }
            if c == 123 || c == 91 { depth += 1 }
            if c == 125 || c == 93 { depth -= 1 }
            guard (0...12).contains(depth) else { throw Issue.invalid }
        }
        func count(_ value:Any) -> Int {
            if let obj = value as? Object { return obj.values.reduce(obj.count) { $0 + count($1) } }
            if let arr = value as? [Any] { return arr.reduce(0) { $0 + count($1) } }
            return 0
        }
        guard let root = try? JSONSerialization.jsonObject(with:data) as? Object,
              count(root) == fields else { throw Issue.invalid }
        return root
    }
}

/// Only a recent main-session observation. It has no verified account and
/// is never stored in a cursor, ledger, backup, or the official quota monitor.
/// https://github.com/openai/codex/blob/main/codex-rs/protocol/src/protocol.rs
public struct CodexSessionQuota:Sendable {
    public let date:Date
    public let report:CLIQuotaReport?

    public func merging(_ other:Self) -> Self {
        if date != other.date { return date > other.date ? self : other }
        guard let report, let rhs = other.report, report.windows == rhs.windows else {
            return Self(date:date,report:nil)
        }
        return self
    }

    static func sample(_ line:ImportObject,bytes:Data,session:String,now:Date,batch:ImportBatch) -> Self? {
        guard line.field("type") == "event_msg", let p = line.object("payload"),
              p.field("type") == "token_count", let limits = p.object("rate_limits"),
              limits.field("limit_id") == "codex",
              let date = try? ImportBatch.timestamp(line.required("timestamp")),
              date <= now, now.timeIntervalSince(date) < 300,
              !batch.excludes(date,cumulative:false,created:nil) else { return nil }
        for envelope in [line,p] {
            for key in ["session_id","thread_id"] where envelope[key] != nil {
                guard envelope.field(key)?.utf8.elementsEqual(session.utf8) == true else { return nil }
            }
        }
        let value = try? CLIQuotaReport.sessionLimits(limits,bytes:bytes,date:date,now:now)
        return Self(date:date,report:value)
    }
}

extension CLIQuotaReport {
    fileprivate static func sessionLimits(_ limits:ImportObject,bytes:Data,date:Date,now:Date) throws -> Self {
        // Duplicate keys or spending restrictions cannot substantiate availability.
        _ = try object(bytes)
        guard limits["spend_control_reached"] == nil || limits["spend_control_reached"] is NSNull ||
                (try? booleanFlag(limits["spend_control_reached"])) == false,
              limits["rate_limit_reached_type"] == nil || limits["rate_limit_reached_type"] is NSNull ||
                limits["rate_limit_reached_type"] as? String == "rate_limit_reached" else { throw Issue.invalid }
        var windows = [Window]()
        for slot in ["primary","secondary"] {
            guard let value = limits[slot], !(value is NSNull) else { continue }
            guard let item = value as? Object else { throw Issue.invalid }
            let minutes = try number(item["window_minutes"],max:10080)
            guard minutes == 300 || minutes == 10080 else { throw Issue.invalid }
            let used = try number(item["used_percent"],max:100)
            let epoch = try number(item["resets_at"],max:253402300799)
            let reset = Date(timeIntervalSince1970:epoch)
            guard epoch.rounded() == epoch, reset.timeIntervalSince(date) <= minutes*60+60 else { throw Issue.invalid }
            windows.append(Window(label:minutes == 300 ? "five_hour" : "seven_day",
                                  remaining:(100-used)/100,reset:reset))
        }
        guard Set(windows.map(\.label)).count == windows.count,
              let report = Self(windows.sorted { $0.remaining == $1.remaining ? $0.label < $1.label : $0.remaining < $1.remaining },
                                observed:date,fileDate:date,at:now) else { throw Issue.stale }
        return report
    }

    private static func booleanFlag(_ raw:Any?) throws -> Bool {
        guard let value = raw as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { throw Issue.invalid }
        return value.boolValue
    }
}

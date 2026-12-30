import Foundation

/// Cheap preflight only. SQLite transactions and Sparkle still handle a disk
/// that fills up after the check. Never use purgeable or "important" capacity.
public enum UpgradeSafety {
    public enum Failure: Error, Equatable { case origin, size, capacityUnknown, insufficientSpace }

    public static func available(at directory: URL) -> Int64? {
        guard let bytes = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
            .volumeAvailableCapacity else { return nil }
        return Int64(bytes)
    }

    public static func checkSpace(bytes: UInt64, free: Int64?) throws {
        // Allow for staging, the expanded copy and transaction or rollback files.
        let reserve: Int64 = 32 * 1024 * 1024
        guard bytes > 0, bytes <= UInt64((Int64.max - reserve) / 3) else { throw Failure.size }
        guard let free, free >= 0 else { throw Failure.capacityUnknown }
        guard free >= Int64(bytes) * 3 + reserve else { throw Failure.insufficientSpace }
    }

    public static func checkOrigin(feed: URL?, package: URL?) throws {
        guard let feed, let package, let host = feed.host, !host.isEmpty,
              package.host?.lowercased() == host.lowercased() else { throw Failure.origin }
        for url in [feed, package] {
            guard url.scheme == "https", (url.port ?? 443) == 443, url.user == nil,
                  url.password == nil, url.fragment == nil else { throw Failure.origin }
        }
    }
}

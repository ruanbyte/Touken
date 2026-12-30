import CryptoKit
import Darwin
import Foundation

/// A grant belongs to a directory, not to whichever folder occupies its path.
/// Read the volume and object attributes from the same open descriptor.
public struct FolderIdentity:Codable,Hashable,Sendable {
    private let volume:Data?
    private let device:dev_t?
    private let inode:ino_t
    private let born:Int
    private let nanos:Int

    init(_ fd:Int32,_ info:stat) {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.volattr = ATTR_VOL_INFO | UInt32(ATTR_VOL_UUID)
        // UInt32 buffer size followed by uuid_t (16 bytes).
        var result = [UInt8](repeating:0,count:20)
        if fgetattrlist(fd,&attributes,&result,result.count,0) == 0,
           result.withUnsafeBytes({ $0.loadUnaligned(as:UInt32.self) }) == 20,
           result.dropFirst(4).contains(where:{ $0 != 0 }) {
            volume = Data(result.dropFirst(4))
            device = nil
        } else {
            // Filesystems without a volume UUID may need reauthorization
            // after a remount that changes the device number.
            volume = nil
            device = info.st_dev
        }
        inode = info.st_ino
        born = info.st_birthtimespec.tv_sec
        nanos = info.st_birthtimespec.tv_nsec
    }

    public func matchesSingleFile(_ fd:Int32) -> Bool {
        var info = stat()
        return fstat(fd,&info) == 0 && info.st_mode & S_IFMT == S_IFREG &&
            info.st_nlink == 1 && FolderIdentity(fd,info) == self
    }

    public static func read(_ url:URL) throws -> Self { try FolderReader(url).identity }

    // Traversal rejects cross-device entries before checking the directory.
    fileprivate init(onVolumeOf root: Self, child: stat) {
        volume = root.volume
        device = root.device
        inode = child.st_ino
        born = child.st_birthtimespec.tv_sec
        nanos = child.st_birthtimespec.tv_nsec
    }
}

/// A deny rule grants no access and stores neither a bookmark nor a folder name.
public struct FolderExclusion: Codable, Hashable, Sendable {
    fileprivate let pathDigest: Data
    fileprivate let identity: FolderIdentity

    public init(_ url: URL) throws {
        let reader = try FolderReader(url)
        identity = reader.identity
        pathDigest = Self.digest(try reader.canonicalPath())
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        pathDigest = try fields.decode(Data.self, forKey: .pathDigest)
        guard pathDigest.count == SHA256.Digest.byteCount else {
            throw DecodingError.dataCorruptedError(forKey: .pathDigest, in: fields,
                                                    debugDescription: "Invalid folder digest length")
        }
        identity = try fields.decode(FolderIdentity.self, forKey: .identity)
    }

    public func matches(_ other: Self) -> Bool {
        pathDigest == other.pathDigest || identity == other.identity
    }

    public func covers(_ url: URL) throws -> Bool {
        try Self.covers(url, rules: [self])
    }

    public static func covers(_ url: URL, rules: [Self]) throws -> Bool {
        guard !rules.isEmpty else { return false }
        let reader = try FolderReader(url)
        return try FolderExclusionIndex(Set(rules), reader: reader).coversRoot
    }

    fileprivate static func digest(_ path: String) -> Data {
        Data(SHA256.hash(data: Data(path.precomposedStringWithCanonicalMapping.utf8)))
    }

}

/// Lives only for a single pass. Resolve the authorized root once and
/// check each directory against both indexes before entering it.
private struct FolderExclusionIndex {
    let identities: Set<FolderIdentity>
    let pathDigests: Set<Data>
    let rootPrefix: String
    let coversRoot: Bool

    init(_ rules: Set<FolderExclusion>, reader: FolderReader) throws {
        identities = Set(rules.map(\.identity))
        pathDigests = Set(rules.map(\.pathDigest))
        var path = try reader.canonicalPath()
        rootPrefix = path == "/" ? path : path + "/"
        // Compare complete components of the authorized descriptor's path.
        // Never open or stat ancestors outside the grant to learn their identities.
        var covered = identities.contains(reader.identity)
        while !covered {
            covered = pathDigests.contains(FolderExclusion.digest(path))
            if path == "/" { break }
            path = (path as NSString).deletingLastPathComponent
        }
        coversRoot = covered
    }
}

// Hold the authorized root open. Reopen each relative path against that descriptor,
// never against a string built by appending an untrusted filename to the root URL.
struct FolderFile {
    struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: Int
        let modified, changed: timespec

        init(_ s: stat) {
            device = s.st_dev
            inode = s.st_ino
            size = Int(s.st_size)
            modified = s.st_mtimespec
            changed = s.st_ctimespec
        }

        static func == (a: Self, b: Self) -> Bool {
            a.device == b.device && a.inode == b.inode && a.size == b.size &&
            a.modified.tv_sec == b.modified.tv_sec && a.modified.tv_nsec == b.modified.tv_nsec &&
            a.changed.tv_sec == b.changed.tv_sec && a.changed.tv_nsec == b.changed.tv_nsec
        }
    }

    let path: String
    let stamp: Stamp
    var compressed: Bool { path.hasSuffix(".jsonl.zst") }
}

/// OpenCode stores message headers and text parts in separate trees. Restrict
/// both the grant and each directory entry before inspecting any child.
private enum OpenCodeRoot: Equatable {
    case messages
    case session(String)

    static func identifier(_ name: String, prefix: String) -> Bool {
        name.hasPrefix(prefix) && name.utf8.count > prefix.utf8.count && name.utf8.count <= 128 &&
            name.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
                (97...122).contains($0) || $0 == 45 || $0 == 95 }
    }

    init(_ path: String) throws {
        let parts = path.split(separator: "/")
        guard !parts.contains("."), !parts.contains("..") else { throw LocalError.notPermitted }
        if parts.suffix(2).elementsEqual(["storage", "message"]) {
            self = .messages
        } else if parts.dropLast().suffix(2).elementsEqual(["storage", "message"]),
                  let session = parts.last, Self.identifier(String(session), prefix: "ses_") {
            self = .session(String(session))
        } else {
            throw LocalError.notPermitted
        }
        // A nested lookalike cannot turn a part, session, or deeper message
        // subtree into an authorized root, even when picked directly.
        let ancestors = parts.dropLast(self == .messages ? 2 : 3)
        for (parent, child) in zip(ancestors, ancestors.dropFirst()) where parent == "storage" {
            guard child != "part", child != "session", child != "message" else { throw LocalError.notPermitted }
        }
    }
}

// CodeBurn src/providers/pi.ts (AgentSeal 2026, MIT): one project directory
// below sessions. OMP may also keep a directory of agent logs per project.
// Attribute these otherwise identical JSONL formats by their explicit roots.
private struct PiRoot: Equatable {
    let provider: Provider
    let depth: Int
    var deepest: Int { provider == .omp ? 2 : 1 }

    init(_ path: String, provider: Provider) throws {
        let parts = path.split(separator: "/")
        guard provider.usesPiSessions, !parts.contains("."), !parts.contains(".."),
              let tool = parts.firstIndex(where: { $0 == ".pi" || $0 == ".omp" }),
              parts[tool...].prefix(3).elementsEqual([provider == .pi ? ".pi" : ".omp", "agent", "sessions"])
        else { throw LocalError.notPermitted }
        self.provider = provider
        let selected = parts.dropFirst(tool + 3)
        depth = selected.count
        guard depth <= deepest, !selected.contains(where: { $0.hasPrefix(".") })
        else { throw LocalError.notPermitted }
    }
}

private extension Provider {
    func accepts(_ name: String) -> Bool {
        switch self {
        case .codex:
            return name == "codex.jsonl" || (name.hasPrefix("rollout-") && name.hasSuffix(".jsonl"))
        case .claude:
            return name.hasSuffix(".jsonl") && (name == "claude.jsonl" || name.hasPrefix("agent-")
                || UUID(uuidString: String(name.dropLast(6))) != nil)
        case .gemini:
            return name == "gemini.json" || name == "gemini.jsonl" ||
                (name.hasPrefix("session-") && (name.hasSuffix(".json") || name.hasSuffix(".jsonl")))
        case .cursor:
            return name.hasSuffix(".csv") && (name == "cursor.csv" || name.hasPrefix("cursor-usage")
                || name.hasPrefix("usage-events"))
        case .antigravity:
            return name == "antigravity-statusline.jsonl" || name == "antigravity.jsonl"
        case .copilot, .grokBuild: return false
        case .opencode:
            return name.hasSuffix(".json") && OpenCodeRoot.identifier(String(name.dropLast(5)), prefix: "msg_")
        case .cline, .kilo, .ibmBob:
            return name == "ui_messages.json"
        case .pi, .omp:
            return name.hasSuffix(".jsonl")
        }
    }
}

// CodeBurn src/providers/gemini.ts (AgentSeal 2026, MIT).
// Keep manually exported folders separate from Gemini's live storage.
public enum GeminiRoot: Int, Codable, Sendable {
    case projects = 0, project, chats

    public static func scope(_ url:URL) throws -> Self? {
        let parts = url.standardizedFileURL.pathComponents
        guard let root = parts.lastIndex(where: { $0.lowercased() == ".gemini" }) else { return nil }
        let tail = parts.dropFirst(root + 1)
        guard tail.first == "tmp", let scope = Self(rawValue:tail.count - 1),
              scope != .chats || tail.last == "chats",
              !tail.contains(where:{ $0.hasPrefix(".") }) else { throw LocalError.notPermitted }
        return scope
    }
}

final class FolderReader {
    let identity:FolderIdentity
    static let budget = 512 * 1024 * 1024
    static let lineLimit = 1024 * 1024
    // Codex embeds images in otherwise ordinary JSON records. Validate
    // these records in full instead of losing every fork of their parent.
    // Only new Codex grants opt in. Headers and other providers stay at 1 MiB.
    static let codexBodyLimit = 10 * 1024 * 1024
    private let root: Int32
    private let device: dev_t
    private let openCodeRoot: OpenCodeRoot?
    private let piRoot: PiRoot?
    private let geminiRoot: GeminiRoot?
    let piPath: String?
    private let taskProvider: Provider?
    private let selectedTask: String?
    // The second grant shares the main scan's limits, parent graph and
    // deduplication. NUL cannot occur in an actual directory entry.
    private static let secondaryPrefix = "\0archive/"
    private var archive:FolderReader?
    func attachArchive(_ url:URL,identity expected:FolderIdentity,rules:Set<FolderExclusion>) throws {
        let path = SelectedFile.noFollowURL(url)
        guard includeCompressed, path.pathComponents.suffix(2).elementsEqual([".codex","archived_sessions"]),
              !path.pathComponents.contains("..") else { throw LocalError.notPermitted }
        let second = try FolderReader(path,exclusions:rules,provider:.codex,includeCompressed:true)
        guard second.identity == expected, expected != identity,
              (try second.canonicalPath() as NSString).pathComponents.suffix(2).elementsEqual([".codex","archived_sessions"])
        else { throw LocalError.notPermitted }
        archive = second
    }

    private var matched = 0
    private(set) var excludedFolders = 0
    private var exclusions: FolderExclusionIndex?
    private var remaining = 24_000
    private var remainingLines = 500_000
    var remainingWitnesses = 100_000
    var remainingArchiveEntries = 50_000
    private let includeCompressed: Bool
    private var remainingExpanded = FolderReader.budget
    private(set) var files: [FolderFile] = []
    private(set) var bytesRead = 0
    var issues: Set<ScanIssue> = []
    var partial: Bool { !issues.isEmpty }

    func note(_ error: Error) {
        switch error {
        case LocalError.tooLarge: issues.insert(.capacity)
        case is ImportIssue: issues.insert(.invalid)
        default: issues.insert(.inaccessible)
        }
    }

    init(_ url: URL, exclusions: Set<FolderExclusion> = [], provider: Provider? = nil,
         includeCompressed: Bool = false, expandedBudget: Int = FolderReader.budget) throws {
        self.includeCompressed = provider == .codex && includeCompressed
        remainingExpanded = min(expandedBudget,Self.budget)
        guard provider != .copilot, url.isFileURL, !url.path.utf8.contains(0) else { throw LocalError.notPermitted }
        openCodeRoot = provider == .opencode ? try OpenCodeRoot(url.path) : nil
        geminiRoot = provider == .gemini ? try GeminiRoot.scope(url) : nil
        if let provider, provider.usesPiSessions {
            piRoot = try PiRoot(url.path, provider: provider)
            piPath = url.path
        } else {
            piRoot = nil
            piPath = nil
        }
        taskProvider = provider?.usesClineTasks == true ? provider : nil
        if let taskProvider, !taskProvider.acceptsTaskFolder(url) { throw LocalError.notPermitted }
        selectedTask = taskProvider?.taskID(for: url.appendingPathComponent("ui_messages.json", isDirectory: false))
        let strict = openCodeRoot != nil || taskProvider != nil || piRoot != nil || geminiRoot != nil
        let selected = strict ? SelectedFile.noFollowURL(url) : url
        let noFollow = strict ? O_NOFOLLOW_ANY : O_NOFOLLOW
        let fd = selected.withUnsafeFileSystemRepresentation { path in
            path.map { open($0, O_DIRECTORY | O_RDONLY | O_NONBLOCK | noFollow | O_CLOEXEC) } ?? -1
        }
        guard fd >= 0 else { throw LocalError.notPermitted }
        var s = stat()
        guard fstat(fd, &s) == 0 else { close(fd); throw LocalError.notPermitted }
        root = fd
        device = s.st_dev
        identity = FolderIdentity(fd,s)
        if provider == .gemini {
            let actual = URL(fileURLWithPath:try canonicalPath(),isDirectory:true)
            guard try GeminiRoot.scope(actual) == geminiRoot else { throw LocalError.notPermitted }
        }
        if let openCodeRoot {
            guard try OpenCodeRoot(canonicalPath()) == openCodeRoot else { throw LocalError.notPermitted }
        }
        if let piRoot {
            guard try PiRoot(canonicalPath(), provider: piRoot.provider) == piRoot else { throw LocalError.notPermitted }
        }
        if let taskProvider {
            let actual = URL(fileURLWithPath: try canonicalPath(), isDirectory: true)
            guard taskProvider.acceptsTaskFolder(actual),
                  taskProvider.taskID(for: actual.appendingPathComponent("ui_messages.json", isDirectory: false)) == selectedTask
            else { throw LocalError.notPermitted }
        }
        if !exclusions.isEmpty {
            let index = try FolderExclusionIndex(exclusions, reader: self)
            guard !index.coversRoot else { throw LocalError.notPermitted }
            self.exclusions = index
        }
    }

    deinit { close(root) }

    fileprivate func canonicalPath() throws -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(root, F_GETPATH, &buffer) == 0,
              let path = String(validatingUTF8: buffer), path.hasPrefix("/")
        else { throw LocalError.notPermitted }
        return path
    }

    func discover(_ provider: Provider, unchanged: (FolderFile) -> Bool) throws {
        guard (provider == .opencode) == (openCodeRoot != nil),
              (provider.usesPiSessions ? provider : nil) == piRoot?.provider,
              (provider.usesClineTasks ? provider : nil) == taskProvider else { throw LocalError.notPermitted }
        try visit(".", depth: 0, provider: provider, unchanged: unchanged)
        if let archive {
            archive.remaining = remaining
            archive.matched = matched
            try archive.discover(.codex) { item in
                let scoped = FolderFile(path:Self.secondaryPrefix + item.path,stamp:item.stamp)
                if !unchanged(scoped) { self.include(scoped) }
                return true
            }
            issues.formUnion(archive.issues)
            excludedFolders += archive.excludedFolders
        }
    }

    func taskID(_ file: FolderFile) throws -> String {
        let parts = file.path.split(separator: "/")
        guard taskProvider != nil, parts.last == "ui_messages.json" else { throw ImportIssue.invalid }
        if let selectedTask, parts.count == 1 { return selectedTask }
        guard selectedTask == nil, parts.count == 2, Provider.validTaskID(String(parts[0]))
        else { throw ImportIssue.invalid }
        return String(parts[0])
    }

    func openCodeIDs(_ file: FolderFile) throws -> (session: String, message: String) {
        let parts = file.path.split(separator: "/")
        guard let name = parts.last else { throw ImportIssue.invalid }
        let message = String(name.dropLast(5))
        switch openCodeRoot {
        case .messages where parts.count == 2: return (String(parts[0]), message)
        case .session(let session) where parts.count == 1: return (session, message)
        default: throw ImportIssue.invalid
        }
    }

    func include(_ file: FolderFile) {
        if files.isEmpty { files.reserveCapacity(matched) }
        files.append(file)
    }

    func prioritize() {
        files.sort { $0.path > $1.path } // prefer recent dated logs within the read budget
    }

    private func visit(_ path: String, depth: Int, provider: Provider, unchanged: (FolderFile) -> Bool) throws {
        let fd = openat(root, path, O_DIRECTORY | O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        var dirInfo = stat()
        guard fd >= 0, fstat(fd, &dirInfo) == 0, dirInfo.st_dev == device, let dir = fdopendir(fd) else {
            if fd >= 0 { close(fd) }
            if depth == 0 { throw LocalError.notPermitted }
            issues.insert(.inaccessible)
            return
        }
        defer { closedir(dir) }
        // Recheck the opened directory in case it was replaced after fstatat.
        if let exclusions, depth > 0 {
            let opened = FolderIdentity(onVolumeOf: identity, child: dirInfo)
            if exclusions.identities.contains(opened) {
                excludedFolders += 1
                return
            }
        }
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(dir) else {
                if errno != 0 {
                    if depth == 0 { throw LocalError.notPermitted }
                    issues.insert(.inaccessible)
                }
                break
            }
            guard remaining > 0 else { issues.insert(.capacity); return }
            remaining -= 1
            let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                String(bytes: $0.prefix(Int(entry.pointee.d_namlen)), encoding: .utf8)
            }
            guard let name, !name.hasPrefix("."), !name.contains("/") else { continue }
            let piDepth = (piRoot?.depth ?? 0) + depth
            let archive = includeCompressed && name.hasSuffix(".jsonl.zst") && provider.accepts(String(name.dropLast(4)))
            let matches = (piRoot == nil || piDepth > 0) && (provider.accepts(name) || archive)
            let geminiLevel = geminiRoot.flatMap { GeminiRoot(rawValue:$0.rawValue + depth) }
            if geminiLevel == .project && name != "chats" { continue }
            if geminiLevel == .chats && !(matches && name.hasPrefix("session-")) { continue }
            if let piRoot, piDepth == piRoot.deepest, !matches { continue }
            let sessionLevel = depth == 0 && (openCodeRoot == .messages || (taskProvider != nil && selectedTask == nil))
            if openCodeRoot != nil {
                guard sessionLevel ? OpenCodeRoot.identifier(name, prefix: "ses_") : matches else { continue }
            } else if taskProvider != nil {
                // Never inspect siblings such as api_conversation_history.json.
                guard sessionLevel ? Provider.validTaskID(name) : matches else { continue }
            }
            var s = stat()
            guard fstatat(fd, name, &s, AT_SYMLINK_NOFOLLOW) == 0, s.st_dev == device else {
                issues.insert(.inaccessible)
                continue
            }
            let relative = path == "." ? name : path + "/" + name
            if let geminiLevel, (geminiLevel != .chats) != ((s.st_mode & S_IFMT) == S_IFDIR) { continue }
            if piRoot != nil, (s.st_mode & S_IFMT) == S_IFLNK {
                issues.insert(.inaccessible)
                continue
            }
            if openCodeRoot != nil || taskProvider != nil, sessionLevel != ((s.st_mode & S_IFMT) == S_IFDIR) {
                issues.insert(.inaccessible)
                continue
            }
            if (s.st_mode & S_IFMT) == S_IFDIR {
                if let piRoot, piDepth >= piRoot.deepest { continue }
                if let exclusions {
                    let digest = FolderExclusion.digest(exclusions.rootPrefix + relative)
                    let child = FolderIdentity(onVolumeOf: identity, child: s)
                    if exclusions.pathDigests.contains(digest) || exclusions.identities.contains(child) {
                        excludedFolders += 1
                        continue
                    }
                }
                guard depth < 6 else { issues.insert(.capacity); continue }
                try visit(relative, depth: depth + 1, provider: provider, unchanged: unchanged)
            } else if !matches, provider == .codex,
                      let dot = name.lastIndex(of: "."), ["gz", "zst", "zip", "bz2", "xz"].contains(name[name.index(after: dot)...]),
                      provider.accepts(String(name[..<dot])) {
                // Recognize an unavailable archive by name only. Never open,
                // inflate or write to a compressed file inside the grant.
                issues.insert(.inaccessible)
            } else if matches {
                guard matched < 4096 else { issues.insert(.capacity); remaining = 0; return }
                guard (s.st_mode & S_IFMT) == S_IFREG, s.st_nlink == 1 else { issues.insert(.inaccessible); continue }
                matched += 1
                let file = FolderFile(path: relative, stamp: .init(s))
                if !unchanged(file) { files.append(file) }
            }
        }
    }

    func withFile<T>(_ file: FolderFile, _ body: (Int32) throws -> T) throws -> T {
        if file.path.hasPrefix(Self.secondaryPrefix) {
            guard let archive else { throw LocalError.notPermitted }
            let local = FolderFile(path:String(file.path.dropFirst(Self.secondaryPrefix.count)),stamp:file.stamp)
            return try archive.withFile(local,body)
        }
        let fd = openat(root, file.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw LocalError.notPermitted }
        defer { close(fd) }
        func verify() throws {
            var s = stat()
            guard fstat(fd, &s) == 0, (s.st_mode & S_IFMT) == S_IFREG, s.st_nlink == 1,
                  FolderFile.Stamp(s) == file.stamp else { throw LocalError.invalid }
        }
        try verify()
        let value = try body(fd)
        try verify()
        return value
    }

    func read(_ fd: Int32, at offset: Int, count: Int) throws -> Data {
        try Task.checkCancellation()
        guard count <= Self.budget - bytesRead else { throw LocalError.tooLarge }
        var data = Data(count: count)
        var used = 0
        while used < count {
            let n = data.withUnsafeMutableBytes { buffer in
                pread(fd, buffer.baseAddress!.advanced(by: used), count - used, off_t(offset + used))
            }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw LocalError.invalid }
            used += n
            bytesRead += n
        }
        return data
    }

    // A growth check is deliberately bounded. A manual refresh revalidates the entire file.
    func boundary(_ fd: Int32, size: Int) throws -> SHA256.Digest {
        let n = min(size, 128)
        var sample = try read(fd, at: 0, count: n)
        let tail = min(size - n, 128)
        sample += try read(fd, at: size - tail, count: tail)
        return SHA256.hash(data: sample)
    }

    // Oversize records are discarded through LF, never restarted in their middle.
    // Return the end of the last *complete* line. No unfinished text survives this scan.
    func lines(_ fd: Int32, from start: Int, to end: Int, header: Bool = false, compressed: Bool = false,
               progress: (@Sendable (FolderScanProgress) -> Void)? = nil,
               _ process: (Data?) throws -> Bool) throws -> Int {
        guard end - start <= Self.budget - bytesRead else { throw LocalError.tooLarge }
        func publish(_ position: Int) throws {
            guard let progress else { return }
            progress(.reading(processed: position - start, total: end - start))
            try Task.checkCancellation()
        }
        var offset = start
        var complete = start
        var line = Data()
        var overflow = false
        var more = true
        try publish(start)
        let limitPerRecord = includeCompressed && !header ? Self.codexBodyLimit : Self.lineLimit
        var skipHeader = compressed && !header
        func accept(_ chunk: Data) throws {
            let previous = complete
            var cursor = 0
            while more && cursor < chunk.count {
                let lf = chunk[cursor...].firstIndex(of: 10)
                let limit = lf ?? chunk.count
                if line.count + limit - cursor > limitPerRecord { overflow = true }
                let fragment = chunk[cursor..<limit]
                guard lf != nil else {
                    if !overflow { line.append(fragment) }
                    break
                }
                cursor = limit + 1
                complete = offset + cursor
                if skipHeader {
                    // A compressed body restarts at byte zero. Its header
                    // already passed the same checks in the indexing pass.
                    skipHeader = false
                    line.removeAll(keepingCapacity:true)
                    overflow = false
                    continue
                }
                guard remainingLines > 0 else { throw LocalError.tooLarge }
                remainingLines -= 1
                if overflow {
                    more = try process(nil)
                } else if line.isEmpty {
                    // A complete record in this chunk needs no separate Data allocation.
                    more = try process(fragment)
                } else {
                    line.append(fragment)
                    more = try process(line)
                }
                overflow = false
                if !line.isEmpty { line.removeAll(keepingCapacity: true) }
            }
            if !compressed && complete > previous { try publish(complete) }
            offset += chunk.count
        }
        if compressed {
            // Keep physical I/O charged to read(_:at:count:), with a separate
            // ceiling on expansion so small frames cannot bypass the budget.
            guard start == 0 else { throw LocalError.invalid }
            var inflated = 0, lastProgress = 0
            try CodexArchive.blocks(size:end,read:{ try self.read(fd,at:$0,count:$1) }) { chunk, position in
                inflated += chunk.count
                guard inflated <= 256 * 1024 * 1024 else { throw CodexArchive.Failure.oversized }
                guard chunk.count <= remainingExpanded else { throw LocalError.tooLarge }
                remainingExpanded -= chunk.count
                if more { try accept(chunk) }
                if header {
                    guard more else { return false }
                    guard inflated <= Self.lineLimit else { throw CodexArchive.Failure.oversized }
                }
                if position > lastProgress { try publish(position); lastProgress = position }
                // Even after a semantic stop, validate the archive trailer.
                return true
            }
            // Zstandard byte offsets cannot resume a JSONL append. The only
            // reusable position is a complete, validated, unchanged file.
            return !header && complete == offset ? end : 0
        }
        while more && offset < end {
            // Header discovery stops after one line. A small first read avoids
            // pulling 64 KiB of body twice from every cold Codex file.
            let block = header && offset == start ? 4096 : 65536
            try accept(read(fd,at:offset,count:min(block,end-offset)))
        }
        return complete
    }
}

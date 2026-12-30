import Darwin
import Foundation
import SQLite3

// The optional editor index is an independent grant. Never walk up from a
// log grant to look for it, or open any path supplied by the index.
final class GrokBuildScanner {
    private static let logs = [".grok","agent-host-daemon"]
    private static let projects = ["Library","Application Support","Cursor","User","globalStorage"]
    private struct Cached {
        let stamp: FolderFile.Stamp
        let log: GrokBuildLog
    }
    private struct ProjectStamp: Equatable {
        let identity: FolderIdentity
        let files: [CursorSnapshot.Stamp?]
    }
    private var previous = [String:Cached]()
    private var lastIdentity: FolderIdentity?
    private var lastPolicy: CollectionPolicy?
    private var lastProjects: ProjectStamp?
    private var lastIssues = Set<ScanIssue>()
    private var retry = false

    static func accepts(_ url: URL) -> Bool { (try? Directory(url,suffix:logs)) != nil }
    static func acceptsProjects(_ url: URL) -> Bool { (try? Directory(url,suffix:projects)) != nil }

    private final class Directory {
        let fd: Int32
        let identity: FolderIdentity
        let device: dev_t

        init(_ url: URL, suffix: [String], identity: FolderIdentity? = nil,
             exclusions: [FolderExclusion] = []) throws {
            guard url.isFileURL, url.path.hasPrefix("/"), !url.path.utf8.contains(0),
                  (url.host ?? "").isEmpty || url.host == "localhost",
                  !url.pathComponents.contains(".."), !url.pathComponents.contains("."),
                  url.pathComponents.suffix(suffix.count).elementsEqual(suffix)
            else { throw LocalError.notPermitted }
            let folder = SelectedFile.noFollowURL(url)
            let opened = folder.withUnsafeFileSystemRepresentation {
                $0.map { Darwin.open($0,O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY) } ?? -1
            }
            guard opened >= 0 else { throw LocalError.notPermitted }
            do {
                var s = stat()
                var buffer = [CChar](repeating:0,count:Int(MAXPATHLEN))
                guard fstat(opened,&s) == 0, fcntl(opened,F_GETPATH,&buffer) == 0,
                      let path = String(validatingUTF8:buffer),
                      (path as NSString).pathComponents.suffix(suffix.count).elementsEqual(suffix)
                else { throw LocalError.notPermitted }
                let current = FolderIdentity(opened,s)
                guard identity == nil || identity == current else { throw LocalError.notPermitted }
                if !exclusions.isEmpty {
                    let reader = try FolderReader(folder,exclusions:Set(exclusions))
                    guard reader.identity == current else { throw LocalError.notPermitted }
                }
                self.fd = opened; self.identity = current; self.device = s.st_dev
            } catch { close(opened); throw error }
        }
        deinit { close(fd) }

        func files(_ reader: FolderReader) throws -> [FolderFile] {
            let copy = dup(fd)
            guard copy >= 0 else { throw LocalError.notPermitted }
            guard let dir = fdopendir(copy) else { close(copy); throw LocalError.notPermitted }
            defer { closedir(dir) }
            var files = [FolderFile]()
            for _ in 0..<24_000 {
                try Task.checkCancellation()
                errno = 0
                guard let e = readdir(dir) else {
                    if errno != 0 { throw LocalError.notPermitted }
                    return files
                }
                let count = Int(e.pointee.d_namlen)
                let name = withUnsafeBytes(of:&e.pointee.d_name) { String(bytes:$0.prefix(count),encoding:.utf8) }
                guard let name, name == "daemon.log" ||
                        name.range(of:#"^daemon\.log\.[0-9]{1,5}\z"#,options:.regularExpression) != nil else { continue }
                var s = stat()
                guard fstatat(fd,name,&s,AT_SYMLINK_NOFOLLOW) == 0, s.st_dev == device,
                      s.st_nlink == 1, s.st_mode & S_IFMT == S_IFREG
                else { reader.issues.insert(.inaccessible); continue }
                guard files.count < 4096 else { throw LocalError.tooLarge }
                files.append(FolderFile(path:name,stamp:.init(s)))
            }
            throw LocalError.tooLarge
        }
    }

    func scan(_ url: URL, identity: FolderIdentity?, force: Bool, policy: CollectionPolicy,
              exclusions: [FolderExclusion], projectStorage: URL? = nil,
              projectIdentity: FolderIdentity? = nil) throws -> FolderScan {
        try Task.checkCancellation()
        guard !policy.paused else { throw LocalError.notPermitted }
        let dir = try Directory(url,suffix:Self.logs,identity:identity ?? lastIdentity)
        guard lastIdentity == nil || lastIdentity == dir.identity else { throw LocalError.notPermitted }
        let reader = try FolderReader(SelectedFile.noFollowURL(url),exclusions:Set(exclusions))
        guard reader.identity == dir.identity else { throw LocalError.notPermitted }
        let files = try dir.files(reader)
        let reset = force || policy.gaps != lastPolicy?.gaps || dir.identity != lastIdentity
        var changed = reset || files.count != previous.count || retry
        var next = [String:Cached]()
        var count = 0
        for file in files.sorted(by:{ $0.path < $1.path }) {
            try Task.checkCancellation()
            do {
                let entry: Cached
                if !reset, let old = previous[file.path], old.stamp == file.stamp { entry = old }
                else {
                    changed = true
                    let log = try GrokBuildLog.read(file,reader:reader,policy:policy)
                    entry = Cached(stamp:file.stamp,log:log)
                }
                count += entry.log.count
                guard count <= 100_000 else { reader.issues.insert(.capacity); break }
                next[file.path] = entry
            } catch is CancellationError { throw CancellationError() }
            catch { reader.note(error) }
        }
        let logs = next.values.map(\.log)
        var projects: ProjectStamp?
        var remaining = CursorSnapshot.limit * 2
        var paths = [String:String]()
        if let projectStorage, logs.contains(where:\.hasConversations) {
            do {
                let index = try Directory(projectStorage,suffix:Self.projects,identity:projectIdentity,exclusions:exclusions)
                let stamps = try CursorSnapshot.stamps(index.fd,name:"state.vscdb")
                projects = ProjectStamp(identity:index.identity,files:stamps)
                if stamps[0] == nil { reader.issues.insert(.inaccessible) }
                else if changed || projects != lastProjects {
                    let ids = logs.reduce(into:Set<String>()) { $0.formUnion($1.conversations) }
                    let data = try CursorSnapshot.read(index.fd,name:"state.vscdb",remaining:&remaining)
                    paths = try Self.projectPaths(data,matching:ids)
                    guard try CursorSnapshot.stamps(index.fd,name:"state.vscdb") == stamps,
                          try FolderIdentity.read(projectStorage) == index.identity else { throw DatabaseImportError.active }
                }
            } catch is CancellationError { throw CancellationError() }
            catch {
                paths.removeAll()
                reader.issues.insert((error as? DatabaseImportError) == .limit ? .capacity : .inaccessible)
            }
        }
        try Task.checkCancellation()
        guard try FolderIdentity.read(url) == dir.identity else { throw LocalError.notPermitted }
        if !changed, reader.issues.isEmpty, projects == lastProjects {
            return FolderScan(report:nil,coverageSkips:nil,bytesRead:0,matched:files.count,
                              partial:!lastIssues.isEmpty,indexLimited:false,issues:lastIssues)
        }
        var report = try GrokBuildLog.report(logs,paths:paths,policy:policy)
        retry = !reader.issues.isEmpty
        report.issues.formUnion(reader.issues)
        lastIssues = report.issues
        lastProjects = projects; lastPolicy = policy; lastIdentity = dir.identity
        previous = next
        let empty = report.rows.isEmpty && report.conflicts.isEmpty
        return FolderScan(report:empty ? nil : report,coverageSkips:empty ? report.skipped : nil,
                          bytesRead:reader.bytesRead + CursorSnapshot.limit * 2 - remaining,matched:files.count,
                          partial:!lastIssues.isEmpty,indexLimited:lastIssues.contains(.capacity),issues:lastIssues)
    }

    private struct Header: Decodable {
        struct Workspace: Decodable {
            struct URI: Decodable {
                let scheme, path: String
                let authority, fsPath: String?
            }
            let id: String
            let uri: URI?
        }
        let composerId: String
        let workspaceIdentifier: Workspace
    }

    private static func projectPaths(_ data: Data, matching ids: Set<String>) throws -> [String:String] {
        try Importer.withSnapshot(data) { db in
            var stmt: OpaquePointer?
            let sql = "SELECT composerId,workspaceId,value FROM composerHeaders LIMIT 50001"
            guard sqlite3_prepare_v3(db,sql,-1,UInt32(SQLITE_PREPARE_NO_VTAB),&stmt,nil) == SQLITE_OK,
                  let stmt else { throw DatabaseImportError.unsupported }
            defer { sqlite3_finalize(stmt) }
            let batch = ImportBatch(provider:.grokBuild)
            var paths = [String:String](), seen = Set<String>()
            for count in 0...50_000 {
                try Task.checkCancellation()
                let result = sqlite3_step(stmt)
                if result == SQLITE_DONE { return paths }
                guard result == SQLITE_ROW else { throw DatabaseImportError.damaged }
                guard count < 50_000 else { throw DatabaseImportError.limit }
                guard let text = sqlite3_column_text(stmt,0), sqlite3_column_bytes(stmt,0) == 36,
                      let uuid = UUID(uuidString:String(cString:text)) else { continue }
                let key = batch.hash(["conversation",uuid.uuidString])
                guard ids.contains(key) else { continue }
                guard seen.insert(key).inserted else { paths[key] = nil; continue }
                guard let workspace = sqlite3_column_text(stmt,1), (1...256).contains(sqlite3_column_bytes(stmt,1)),
                      let raw = sqlite3_column_blob(stmt,2), sqlite3_column_bytes(stmt,2) <= 524_288,
                      let h = try? JSONDecoder().decode(Header.self,from:Data(bytes:raw,count:Int(sqlite3_column_bytes(stmt,2)))),
                      UUID(uuidString:h.composerId) == uuid, !h.workspaceIdentifier.id.utf8.contains(0),
                      h.workspaceIdentifier.id.utf8.elementsEqual(UnsafeBufferPointer(start:workspace,count:Int(sqlite3_column_bytes(stmt,1)))),
                      let uri = h.workspaceIdentifier.uri, uri.scheme == "file", (uri.authority ?? "").isEmpty,
                      uri.path.hasPrefix("/"), !uri.path.hasPrefix("//"), uri.path.utf8.count <= 4096,
                      !uri.path.utf8.contains(0), !uri.path.split(separator:"/").contains(".."),
                      uri.fsPath == nil || uri.fsPath?.utf8.elementsEqual(uri.path.utf8) == true else { continue }
                paths[key] = uri.path
            }
            throw DatabaseImportError.limit
        }
    }
}

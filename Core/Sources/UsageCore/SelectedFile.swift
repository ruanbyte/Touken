import Foundation
import Darwin

extension Importer {
    /// Explicit selection does not grant access to a containing directory.
    /// Use the same bounded, no-follow reader as statement imports.
    public static func selectedOpenCodeMessage(_ url:URL, remaining:Int) throws -> Data {
        guard url.lastPathComponent.hasPrefix("msg_") else { throw LocalError.invalid }
        return try SelectedFile.read(url,extension:"json",limit:min(remaining,4*1024*1024))
    }
}

enum SelectedFile {
    /// Expand the two standard macOS aliases without following any links
    /// inside user-controlled directories. Keep grants on the original URL.
    static func noFollowURL(_ url:URL) -> URL {
        let path = url.path
        guard path.hasPrefix("/var/") || path.hasPrefix("/tmp/") else { return url }
        return URL(fileURLWithPath:"/private" + path,isDirectory:url.hasDirectoryPath)
    }

    static func read(_ url:URL, extension suffix:String, limit:Int) throws -> Data {
        try contents(url,extension:suffix,limit:limit).data
    }

    // An approved report may be rewritten in place. Check its identity on
    // the same descriptor before reading, never by reopening a path.
    static func contents(_ url:URL, extension suffix:String, limit:Int, identify:Bool = false,
                         expected:FolderIdentity? = nil) throws -> (data:Data,modified:Date,identity:FolderIdentity?) {
        guard url.isFileURL, !url.path.utf8.contains(0), !url.pathComponents.contains(".."),
              url.pathExtension.lowercased() == suffix else { throw LocalError.invalid }
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        let fd = noFollowURL(url).withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.open($0, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY) } ?? -1
        }
        guard fd >= 0 else { throw LocalError.notPermitted }
        defer { Darwin.close(fd) }
        var before = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_nlink == 1, before.st_size > 0 else { throw LocalError.invalid }
        guard before.st_size <= limit else { throw LocalError.tooLarge }
        let identity = identify || expected != nil ? FolderIdentity(fd,before) : nil
        if let expected, expected != identity { throw LocalError.notPermitted }
        var data = Data(count: Int(before.st_size))
        try data.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            var cursor = 0
            while cursor < buffer.count {
                try Task.checkCancellation()
                let n = Darwin.read(fd, buffer.baseAddress!.advanced(by: cursor), buffer.count - cursor)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw LocalError.invalid }
                cursor += n
            }
        }
        var after = stat()
        guard fstat(fd, &after) == 0, before.st_size == after.st_size, after.st_nlink == 1,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else { throw LocalError.invalid }
        let modified = Date(timeIntervalSince1970:Double(after.st_mtimespec.tv_sec) + Double(after.st_mtimespec.tv_nsec)/1e9)
        return (data,modified,identity)
    }
}

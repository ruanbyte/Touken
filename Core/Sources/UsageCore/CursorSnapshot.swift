import Darwin
import Foundation

/// SQLite only receives a private memory image. Never open a Cursor database
/// with SQLite itself: even a reader may create a shared-memory sidecar.
/// https://sqlite.org/fileformat.html#the_write_ahead_log
enum CursorSnapshot {
    static let limit = 32 * 1024 * 1024

    struct Stamp:Equatable {
        let device:dev_t, inode:ino_t, size:Int64
        let changed:Int, nanos:Int

        fileprivate init?(_ directory:Int32, _ name:String, device expectedDevice:dev_t) throws {
            var info = stat()
            guard fstatat(directory,name,&info,AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno == ENOENT { return nil }
                throw LocalError.notPermitted
            }
            guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_dev == expectedDevice else { throw LocalError.notPermitted }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            changed = info.st_ctimespec.tv_sec
            nanos = info.st_ctimespec.tv_nsec
        }
    }

    static func stamps(_ fd:Int32, name:String) throws -> [Stamp?] {
        var folder = stat()
        guard !name.isEmpty, name != ".", name != "..", !name.utf8.contains(0), !name.utf8.contains(47),
              fstat(fd,&folder) == 0, folder.st_mode & S_IFMT == S_IFDIR else { throw LocalError.notPermitted }
        return try [name,name+"-wal",name+"-journal"].map { try Stamp(fd,$0,device:folder.st_dev) }
    }

    static func read(_ directory:URL, remaining:inout Int, name:String = "state.vscdb",
                     identity:FolderIdentity? = nil) throws -> Data {
        guard directory.isFileURL, !directory.path.utf8.contains(0), !directory.pathComponents.contains("..") else {
            throw LocalError.notPermitted
        }
        let folder = SelectedFile.noFollowURL(directory)
        let fd = folder.withUnsafeFileSystemRepresentation {
            $0.map { Darwin.open($0,O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC) } ?? -1
        }
        guard fd >= 0 else { throw LocalError.notPermitted }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd,&info) == 0 else { throw LocalError.notPermitted }
        let opened = FolderIdentity(fd,info)
        guard identity == nil || identity == opened else { throw LocalError.notPermitted }
        let data = try read(fd,name:name,remaining:&remaining)
        guard try FolderIdentity.read(folder) == opened else { throw DatabaseImportError.active }
        return data
    }

    // The caller holds an already authorised directory open for this entire pass.
    static func read(_ fd:Int32, name:String, remaining:inout Int) throws -> Data {
        try Task.checkCancellation()
        let before = try stamps(fd,name:name)
        guard let main = before[0], (before[2]?.size ?? 0) == 0 else { throw DatabaseImportError.active }
        let length = before[1]?.size ?? 0
        guard main.size <= limit, length <= limit, main.size + length <= remaining else { throw DatabaseImportError.limit }
        remaining -= Int(main.size + length)

        // Keep reads relative to the validated directory even if the user moves it.
        func contents(_ filename:String, _ expected:Stamp) throws -> Data {
            let file = openat(fd,filename,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard file >= 0 else { throw LocalError.notPermitted }
            defer { Darwin.close(file) }
            var info = stat()
            guard fstat(file,&info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  info.st_dev == expected.device, info.st_ino == expected.inode, info.st_size == expected.size else {
                throw DatabaseImportError.active
            }
            var bytes = Data(count:Int(expected.size))
            try bytes.withUnsafeMutableBytes { (raw:UnsafeMutableRawBufferPointer) in
                var offset = 0
                while offset < raw.count {
                    try Task.checkCancellation()
                    let n = Darwin.read(file,raw.baseAddress!.advanced(by:offset),raw.count-offset)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw DatabaseImportError.active }
                    offset += n
                }
            }
            return bytes
        }
        let bytes = try contents(name,main)
        let wal = try before[1].map { try contents(name+"-wal",$0) } ?? Data()
        guard try stamps(fd,name:name) == before else { throw DatabaseImportError.active }
        return try committed(bytes,wal:wal)
    }

    /// Validate the rolling SQLite checksums before considering a frame.
    /// Apply only frames through the last complete commit, never a writer's tail.
    static func committed(_ main:Data,wal:Data) throws -> Data {
        guard main.count >= 100, main.prefix(16).elementsEqual("SQLite format 3\0".utf8) else { throw DatabaseImportError.damaged }
        if main[18] == 1 && main[19] == 1 {
            guard wal.isEmpty else { throw DatabaseImportError.active }
            return main
        }
        guard main[18] == 2, main[19] == 2 else { throw DatabaseImportError.unsupported }
        let raw = Int(main[16])*256 + Int(main[17])
        let size = raw == 1 ? 65536 : raw
        guard (512...65536).contains(size), size.nonzeroBitCount == 1,
              main.count % size == 0 else { throw DatabaseImportError.damaged }
        var result = main
        if !wal.isEmpty {
            try wal.withUnsafeBytes { (bytes:UnsafeRawBufferPointer) in
                func word(_ i:Int) -> UInt32 { UInt32(bigEndian:bytes.loadUnaligned(fromByteOffset:i,as:UInt32.self)) }
                guard bytes.count >= 32, (bytes.count-32) % (24+size) == 0 else { throw DatabaseImportError.active }
                let magic = word(0)
                guard (magic == 0x377f0682 || magic == 0x377f0683), word(4) == 3007000,
                      word(8) == size else { throw DatabaseImportError.damaged }
                var a:UInt32 = 0, b:UInt32 = 0
                func checksum(_ start:Int, _ count:Int) {
                    for i in stride(from:start,to:start+count,by:8) {
                        let x = word(i), y = word(i+4)
                        a &+= (magic == 0x377f0682 ? x.byteSwapped : x) &+ b
                        b &+= (magic == 0x377f0682 ? y.byteSwapped : y) &+ a
                    }
                }
                checksum(0,24)
                guard a == word(24), b == word(28) else { throw DatabaseImportError.damaged }
                var last:Int?, pages = 0
                for i in stride(from:32,to:bytes.count,by:24+size) {
                    try Task.checkCancellation()
                    if word(i+8) != word(16) || word(i+12) != word(20) {
                        // An old checkpoint can leave earlier-generation frames at the end.
                        guard last != nil else { throw DatabaseImportError.active }
                        break
                    }
                    checksum(i,8)
                    checksum(i+24,size)
                    guard word(i) > 0, a == word(i+16), b == word(i+20) else { throw DatabaseImportError.damaged }
                    if word(i+4) != 0 { last = i; pages = Int(word(i+4)) }
                }
                guard let last else { return }
                guard pages <= limit / size else { throw DatabaseImportError.limit }
                // Apply only the newest committed copy of each page. Reject gaps
                // before allocating space described by an untrusted page count.
                var offsets = [Int:Int]()
                for i in stride(from:32,through:last,by:24+size) {
                    let page = Int(word(i))
                    guard page <= pages else { continue } // Truncated in a later commit.
                    offsets[page] = i+24
                }
                let originalPages = main.count / size
                if pages > originalPages {
                    guard offsets.keys.lazy.filter({ $0 > originalPages }).count == pages-originalPages else {
                        throw DatabaseImportError.damaged
                    }
                }
                result.count = pages * size
                result.withUnsafeMutableBytes { (dest:UnsafeMutableRawBufferPointer) in
                    for (page,start) in offsets {
                        dest.baseAddress!.advanced(by:(page-1)*size)
                            .copyMemory(from:bytes.baseAddress!.advanced(by:start),byteCount:size)
                    }
                }
            }
        }
        guard result.prefix(18) == main.prefix(18), result[18] == 2, result[19] == 2 else {
            throw DatabaseImportError.damaged
        }
        // sqlite3_deserialize accepts self-contained rollback-mode images only.
        result[18] = 1
        result[19] = 1
        return result
    }
}

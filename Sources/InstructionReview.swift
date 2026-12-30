import Darwin
import Foundation

/// A snapshot of the selected project only. No file text or unverified name
/// leaves the scan, including through errors and inaccessible imports.
struct InstructionReview:Sendable {
    struct Entry:Sendable {
        let name:String
        let lines:Int, expandedLines:Int, imports:Int, skipped:Int
        let largest:String?
        let largestLines:Int
        // CodeBurn 0.9.29 uses 13 tokens per line above 200 as a rough
        // comparison. This estimate is neither usage nor measured savings.
        var estimate:Int {max(0,expandedLines-200)*13}
    }
    let entries:[Entry]
    let uniqueFiles:Int, uniqueLines:Int
    var partial:Bool {entries.contains{$0.skipped>0}}

    static func scan(directory:URL)throws->Self {
        try Task.checkCancellation()
        let path=directory.path
        guard directory.isFileURL, (directory.host ?? "").isEmpty, path.hasPrefix("/"), !path.utf8.contains(0)
        else {throw CocoaError(.fileReadInvalidFileName)}
        let root=open(path,O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC|O_RDONLY)
        guard root>=0 else {throw CocoaError(.fileReadNoPermission)}
        defer {close(root)}
        var buffer=[CChar](repeating:0,count:Int(MAXPATHLEN))
        let canonical=fcntl(root,F_GETPATH,&buffer)==0 ? String(cString:buffer):path
        let prefixes=[path,canonical].map{$0.hasSuffix("/") ? $0:$0+"/"}
            .sorted{$0.utf8.count>$1.utf8.count}
        var scanner=Scanner(root:root,prefixes:prefixes)
        return try scanner.review()
    }

    private struct Identity:Hashable {
        let device:dev_t, inode:ino_t
        init(_ metadata:stat) {device=metadata.st_dev;inode=metadata.st_ino}
    }
    private enum Lookup {case absent, skipped, found(Identity)}
    private struct Scanner {
        let root:Int32, prefixes:[String]
        var bytesLeft=8*1024*1024
        var lookups=[String:Lookup]()
        var files=[Identity:Document]()

        mutating func review()throws->InstructionReview {
            var roots=[(String,Lookup)]()
            // Reserve space for the other entry points before descending.
            for name in ["CLAUDE.md",".claude/CLAUDE.md","CLAUDE.local.md"] {
                roots.append((name,try lookup(name,entry:true)))
            }
            var entries=[Entry]()
            for (name,result) in roots {
                switch result {
                case .absent:continue
                case .skipped:
                    entries.append(Entry(name:name,lines:-1,expandedLines:-1,imports:0,skipped:1,largest:nil,largestLines:0))
                case let .found(id):entries.append(try expand(name,id))
                }
            }
            return InstructionReview(entries:entries,uniqueFiles:files.count,uniqueLines:files.values.reduce(0){$0+$1.lines})
        }

        // Traverse breadth first so a long route to a shared file cannot
        // exhaust its depth allowance ahead of a shorter route.
        mutating func expand(_ name:String,_ start:Identity)throws->Entry {
            var queue=[(name,start,0)], index=0
            var visited:Set<Identity>=[start], paths:Set<String>=[name], outside=Set<String>()
            var expanded=0, skipped=0, largest:String?, largestLines=0
            while index<queue.count {
                try Task.checkCancellation()
                let (parent,id,depth)=queue[index]
                index+=1
                let doc=files[id]!
                expanded+=doc.lines
                if doc.truncated {skipped+=1}
                for raw in doc.references {
                    guard let child=resolve(raw,from:parent) else {
                        if outside.insert(raw).inserted {skipped+=1}
                        continue
                    }
                    guard paths.insert(child).inserted else {continue}
                    guard depth<4, case let .found(key)=try lookup(child,entry:false) else {skipped+=1;continue}
                    guard visited.insert(key).inserted else {continue}
                    queue.append((child,key,depth+1))
                    let lines=files[key]!.lines
                    if largest==nil || lines>largestLines ||
                        (lines==largestLines && child.utf8.lexicographicallyPrecedes(largest!.utf8)) {
                        largest=child
                        largestLines=lines
                    }
                }
            }
            return Entry(name:name,lines:files[start]!.lines,expandedLines:expanded,imports:visited.count-1,
                         skipped:skipped,largest:largest,largestLines:largestLines)
        }

        // Reduce dot components lexically. Never probe an outside target to
        // discover whether it exists. Subsequent opens are descriptor-relative.
        func resolve(_ raw:String,from parent:String)->String? {
            guard !raw.isEmpty, raw.utf8.count<=1024, !raw.hasPrefix("~"), !raw.contains("\\"), !raw.hasPrefix("//"),
                  !raw.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else {return nil}
            var pieces=[Substring]()
            var tail=raw[...]
            if raw.hasPrefix("/") {
                guard let prefix=prefixes.first(where:{raw.utf8.starts(with:$0.utf8)}) else {return nil}
                tail=raw.dropFirst(prefix.count)
            } else {pieces=Array(parent.split(separator:"/").dropLast())}
            for piece in tail.split(separator:"/") {
                if piece=="." {continue}
                if piece==".." {
                    guard pieces.popLast() != nil else {return nil}
                } else {pieces.append(piece)}
            }
            let relative=pieces.joined(separator:"/")
            return relative.isEmpty || relative.utf8.count>1024 ? nil:relative
        }

        mutating func lookup(_ name:String,entry:Bool)throws->Lookup {
            try Task.checkCancellation()
            if let known=lookups[name] {return known}
            guard lookups.count<128 else {return .skipped}
            // O_NOFOLLOW_ANY protects every component in one kernel lookup.
            // O_NONBLOCK avoids getting stuck on a named pipe.
            let fd=openat(root,name,O_NOFOLLOW_ANY|O_RDONLY|O_NONBLOCK|O_CLOEXEC)
            guard fd>=0 else {
                if entry && errno==ENOENT {return .absent}
                lookups[name] = .skipped
                return .skipped
            }
            defer {close(fd)}
            lookups[name] = .skipped
            var before=stat()
            guard fstat(fd,&before)==0, before.st_mode&S_IFMT==S_IFREG, before.st_nlink==1,
                  before.st_size>=0, before.st_size<=4*1024*1024 else {return .skipped}
            let id=Identity(before)
            if files[id]==nil {
                let size=Int(before.st_size)
                guard size<=bytesLeft else {return .skipped}
                bytesLeft-=size
                var bytes=[UInt8](repeating:0,count:size)
                let readOK=try bytes.withUnsafeMutableBytes { data -> Bool in
                    var offset=0
                    while offset<size {
                        try Task.checkCancellation()
                        let n=read(fd,data.baseAddress!.advanced(by:offset),min(size-offset,64*1024))
                        if n<0 && errno==EINTR {continue}
                        guard n>0 else {return false}
                        offset+=n
                    }
                    return true
                }
                var after=stat()
                guard readOK, fstat(fd,&after)==0, after.st_nlink==1, before.st_size==after.st_size,
                      before.st_mtimespec.tv_sec==after.st_mtimespec.tv_sec,
                      before.st_mtimespec.tv_nsec==after.st_mtimespec.tv_nsec,
                      before.st_ctimespec.tv_sec==after.st_ctimespec.tv_sec,
                      before.st_ctimespec.tv_nsec==after.st_ctimespec.tv_nsec,
                      !bytes.contains(0), String(bytes:bytes,encoding:.utf8) != nil else {return .skipped}
                files[id]=try Document(&bytes,prefixes:prefixes)
            }
            lookups[name] = .found(id)
            return .found(id)
        }
    }

    /// Scan UTF-8 directly. A very long line or millions of empty lines
    /// should not allocate one string per character or line.
    private struct Document {
        var lines=0, references=[String](), truncated=false
        private var fence:UInt8=0, fenceLength=0, inline=0
        private static let punctuation=".,;!?:)]}，。；！？：）】"

        init(_ bytes:inout [UInt8],prefixes:[String])throws {
            var start=bytes.starts(with:[0xef,0xbb,0xbf]) ? 3:0
            while start<bytes.count {
                if lines%4096==0 {try Task.checkCancellation()}
                var end=start
                while end<bytes.count && bytes[end] != 10 && bytes[end] != 13 {
                    if bytes[end]>=0xc2 && !truncated {normalizeSpace(&bytes,at:end)}
                    end+=1
                }
                lines+=1
                if end==start {inline=0}
                else if !truncated {parse(bytes[start..<end],prefixes:prefixes)}
                start=end+1
                if start<bytes.count && bytes[end]==13 && bytes[start]==10 {start+=1}
            }
        }
        // ECMAScript \s also includes Unicode space separators, line and
        // paragraph separators and U+FEFF. Normalize only those byte runs in
        // our already validated UTF-8 buffer, preserving all path spellings.
        // U+2028/2029 delimit tokens but do not add logical file lines.
        private func normalizeSpace(_ bytes:inout [UInt8],at i:Int) {
            switch bytes[i] {
            case 0xc2 where i+1<bytes.count && bytes[i+1]==0xa0: // U+00A0
                bytes[i]=32;bytes[i+1]=32
            case 0xe1,0xe2,0xe3,0xef:
                guard i+2<bytes.count else {return}
                let scalar=Int(bytes[i]&15)<<12 | Int(bytes[i+1]&63)<<6 | Int(bytes[i+2]&63)
                switch scalar {
                case 0x1680,0x2000...0x200a,0x2028,0x2029,0x202f,0x205f,0x3000,0xfeff:
                    bytes[i]=32;bytes[i+1]=32;bytes[i+2]=32
                default:break
                }
            default:break
            }
        }
        private mutating func parse(_ line:ArraySlice<UInt8>,prefixes:[String]) {
            func space(_ byte:UInt8)->Bool {byte==32 || (9...13).contains(byte)}
            var i=line.startIndex
            let end=line.endIndex
            while i<end && space(line[i]) {i+=1}
            guard i<end else {inline=0;return}
            if line[i]==96 || line[i]==126 {
                let mark=line[i]
                var stop=i+1
                while stop<end && line[stop]==mark {stop+=1}
                if stop-i>=3 {
                    if fence==0 {
                        fence=mark;fenceLength=stop-i;inline=0
                    } else if fence==mark && stop-i>=fenceLength && line[stop...].allSatisfy(space) {
                        fence=0
                    }
                    return
                }
            }
            guard fence==0 else {return}
            while i<end {
                if line[i]==96 {
                    var stop=i+1
                    while stop<end && line[stop]==96 {stop+=1}
                    var slash=i
                    while slash>line.startIndex && line[slash-1]==92 {slash-=1}
                    if (i-slash).isMultiple(of:2) {
                        if inline==0 {inline=stop-i} else if inline==stop-i {inline=0}
                    }
                    i=stop
                    continue
                }
                guard inline==0, line[i]==64, i==line.startIndex || space(line[i-1]) else {i+=1;continue}
                i+=1
                guard i<end else {break}
                // Preserve spaces in the known project root before splitting
                // prose. Quotes can also delimit spaces in the relative tail.
                let token:ArraySlice<UInt8>
                let quoted:Bool
                if line[i]==34, let close=line[(i+1)...].firstIndex(where:{$0==34 || $0==96}),line[close]==34 {
                    quoted=true
                    token=line[(i+1)..<close]
                    i=close+1
                } else {
                    quoted=false
                    let start=i
                    if line[i]==47, let prefix=prefixes.first(where:{line[i...].starts(with:$0.utf8)}) {
                        i+=prefix.utf8.count
                    }
                    while i<end && !space(line[i]) && line[i] != 96 {i+=1}
                    token=line[start..<i]
                }
                let raw=String(decoding:token,as:UTF8.self)
                let scalars=raw.unicodeScalars
                guard let final=scalars.lastIndex(where:{quoted || !Self.punctuation.unicodeScalars.contains($0)}) else {continue}
                let name=scalars[...final]
                guard name.contains("/") || name.contains(".") || name.contains("\\") || name.first=="~" else {continue}
                guard references.count<1024 else {truncated=true;return}
                // Use an empty sentinel for unbounded paths. A long invalid
                // token must not hide subsequent valid references.
                references.append(raw.utf8[..<name.endIndex].count<=1024 ? String(name):"")
            }
        }
    }
}

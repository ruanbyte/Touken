import Darwin
import Foundation

/// A transient review of configured Claude Code extensions. Only the allowlisted
/// identifiers and aggregate evidence below can leave this read-only scanner.
struct ExtensionReview:Sendable {
    struct Entry:Sendable {
        let kind:String, name:String, scope:String
        let calls:Int, last:Date?, status:String
    }
    let entries:[Entry], sessions:Int, partial:Bool, skipped:Int

    static func scan(home:URL,directory:URL?=nil,from:Date,until:Date,coverageGap:Bool=false,
                     visible:@Sendable (Date)->Bool={_ in true})throws->Self {
        try Task.checkCancellation()
        let scanner=Scanner(project:directory?.path)
        let user=try scanner.openRoot(home)
        defer {if user>=0 {close(user)}}
        if user>=0 {
            if let config=try scanner.config(user,".claude.json") {
                scanner.servers(config,scope:"user")
                if let projects=config["projects"] {
                    if let mapping=projects as? Object {
                        if let path=directory?.path {
                            if let local=mapping[path] {scanner.servers(local,scope:"local")}
                        } else {
                            try scanner.checkShadows(mapping)
                        }
                    } else {scanner.skipped+=1}
                }
            }
            try scanner.definitions(user,scope:"user")
        }
        if let directory {
            let folder=try scanner.openRoot(directory)
            if folder>=0 {
                defer {close(folder)}
                if let config=try scanner.config(folder,".mcp.json") {scanner.servers(config,scope:"project")}
                try scanner.definitions(folder,scope:"project")
            }
        }
        if user>=0 {
            try scanner.logs(user,from:from,until:until,visible:visible)
        }
        try Task.checkCancellation()
        return scanner.report(coverageGap:coverageGap)
    }

    private typealias Object=[String:Any]

    // /commands and Skill share a namespace. MCP identifiers in tool names
    // replace punctuation, so several definitions may map to one invocation.
    private struct Target:Hashable {
        let kind:String, name:String
        static let unlisted=Target("","")
        init(_ kind:String,_ name:String) {
            self.kind=kind=="command" ? "skill":kind
            self.name=kind=="mcp" ? name.replacingOccurrences(of:".",with:"_"):name
        }
    }
    private struct Definition:Hashable {
        let kind:String, name:String, scope:String, fallback:Bool
        var target:Target {Target(kind,name)}
    }
    private struct Event:Hashable {
        let session:String, id:String
    }
    private struct Evidence {
        var sessions=Set<String>()
        var uses=[Event:(Target,Date)]()
        var conflicts=Set<Event>()
        mutating func record(_ event:Event,_ target:Target,_ date:Date) {
            guard !conflicts.contains(event) else {return}
            if let (old,earlier)=uses[event] {
                guard old==target else {
                    uses.removeValue(forKey:event)
                    conflicts.insert(event)
                    return
                }
                if earlier<=date {return}
            }
            uses[event]=(target,date)
        }
        mutating func merge(_ file:Evidence) {
            sessions.formUnion(file.sessions)
            conflicts.formUnion(file.conflicts)
            for event in file.conflicts {uses.removeValue(forKey:event)}
            for (event,(target,date)) in file.uses {record(event,target,date)}
        }
    }

    private final class Scanner {
        let project:String?
        init(project:String?) {self.project=project}

        private var names=[Target:Int]()
        private var ambiguousServers=Set<Target>()
        private var items=[String:Definition]()
        private var evidence=Evidence()
        private var configBytes=16*1024*1024, logBytes=512*1024*1024
        private var files=4096, directoryEntries=32768, rows=1_000_000, events=250_000
        var skipped=0

        func report(coverageGap:Bool)->ExtensionReview {
            let gaps=skipped+evidence.conflicts.count
            let count=evidence.sessions.count
            var usage=[Target:(Int,Date)]()
            for (key,date) in evidence.uses.values {
                let (calls,last)=usage[key] ?? (0,date)
                usage[key]=(calls+1,max(last,date))
            }
            let entries=items.values.map { item -> Entry in
                let key=item.target
                let ambiguous=names[key] != 1 || ambiguousServers.contains(key)
                let used=ambiguous ? nil:usage[key]
                let status:String
                if ambiguous {status="ambiguous"}
                else if used != nil {status="used"}
                else if coverageGap || gaps>0 || count<3 || item.fallback {status="unknown"}
                else {status="unseen"}
                return Entry(kind:item.kind,name:item.name,scope:item.scope,calls:used?.0 ?? 0,last:used?.1,status:status)
            }.sorted {($0.scope,$0.kind,$0.name)<($1.scope,$1.kind,$1.name)}
            return ExtensionReview(entries:entries,sessions:count,partial:coverageGap || gaps>0,skipped:gaps)
        }

        // Directory traversal is descriptor-relative. Paths in transcripts
        // participate in lexical filtering only, never in file lookups.
        func openRoot(_ url:URL)throws->Int32 {
            guard url.isFileURL, (url.host ?? "").isEmpty, url.path.hasPrefix("/"),
                  !url.path.utf8.contains(0) else {throw CocoaError(.fileReadInvalidFileName)}
            let fd=open(url.path,O_DIRECTORY|O_NOFOLLOW_ANY|O_RDONLY|O_CLOEXEC)
            if fd<0 {skipped+=1}
            return fd
        }

        private func children(_ root:Int32,_ path:String)throws->[(String,Bool)] {
            try Task.checkCancellation()
            let fd=openat(root,path,O_DIRECTORY|O_NOFOLLOW_ANY|O_RDONLY|O_CLOEXEC)
            guard fd>=0 else {if errno != ENOENT {skipped+=1}; return []}
            guard let stream=fdopendir(fd) else {close(fd); skipped+=1; return []}
            defer {closedir(stream)}
            var result=[(String,Bool)]()
            while true {
                try Task.checkCancellation()
                errno=0
                guard let entry=readdir(stream) else {if errno != 0 {skipped+=1}; break}
                guard directoryEntries>0 else {skipped+=1; break}
                directoryEntries-=1
                let name=withUnsafeBytes(of:&entry.pointee.d_name) {
                    String(bytes:$0.prefix(Int(entry.pointee.d_namlen)),encoding:.utf8)
                }
                guard let name else {skipped+=1; continue}
                guard !name.hasPrefix(".") else {continue}
                switch Int32(entry.pointee.d_type) {
                case DT_DIR:result.append((name,true))
                case DT_REG:result.append((name,false))
                default:skipped+=1
                }
            }
            return result.sorted{$0.0<$1.0}
        }

        // O_NONBLOCK guards against a FIFO swap. Discard evidence from an
        // unstable file, including a transcript appended to during this read.
        private func readFile(_ root:Int32,_ path:String,log:Bool=false,
                              receive:(Data)throws->Void)throws->Bool {
            try Task.checkCancellation()
            guard files>0 else {skipped+=1; return false}
            let fd=openat(root,path,O_NOFOLLOW_ANY|O_NONBLOCK|O_RDONLY|O_CLOEXEC)
            guard fd>=0 else {if log || errno != ENOENT {skipped+=1}; return false}
            defer {close(fd)}
            files-=1
            var before=stat(), after=stat()
            guard fstat(fd,&before)==0, before.st_mode&S_IFMT==S_IFREG, before.st_nlink==1,
                  before.st_size>=0, before.st_size <= (log ? 256:4)*1024*1024,
                  before.st_size <= (log ? logBytes:configBytes) else {skipped+=1; return false}
            var remaining=Int(before.st_size)
            if log {logBytes-=remaining} else {configBytes-=remaining}
            var chunk=Data(count:min(remaining,65536))
            while remaining>0 {
                try Task.checkCancellation()
                let n=chunk.withUnsafeMutableBytes {read(fd,$0.baseAddress,min(remaining,$0.count))}
                if n<0 && errno==EINTR {continue}
                guard n>0 else {skipped+=1; return false}
                try receive(chunk.prefix(n))
                remaining-=n
            }
            guard fstat(fd,&after)==0, after.st_nlink==1, after.st_size==before.st_size,
                  after.st_mtimespec.tv_sec==before.st_mtimespec.tv_sec,
                  after.st_mtimespec.tv_nsec==before.st_mtimespec.tv_nsec,
                  after.st_ctimespec.tv_sec==before.st_ctimespec.tv_sec,
                  after.st_ctimespec.tv_nsec==before.st_ctimespec.tv_nsec else {skipped+=1; return false}
            return true
        }

        private func document(_ root:Int32,_ path:String)throws->Data? {
            var data=Data()
            guard try readFile(root,path,receive:{data.append($0)}) else {return nil}
            guard !data.contains(0), String(data:data,encoding:.utf8) != nil else {skipped+=1; return nil}
            return data
        }

        func config(_ root:Int32,_ path:String)throws->Object? {
            guard let data=try document(root,path) else {return nil}
            guard let config=(try? JSONSerialization.jsonObject(with:data)) as? Object else {skipped+=1; return nil}
            return config
        }

        private func valid(_ name:String,command:Bool=false)->Bool {
            func alphaNumeric(_ c:UInt8)->Bool {
                (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c)
            }
            guard let first=name.utf8.first, alphaNumeric(first), name.utf8.count<=100 else {return false}
            guard name.range(of:#"(?i)(?:^|:)(?:sk-|gh[pousr]_|github_pat_|xox[baprs]-|AKIA|AIza|eyJ[A-Za-z0-9_-]+\.)"#,options:.regularExpression)==nil else {return false}
            return name.utf8.allSatisfy {alphaNumeric($0) || $0==45 || $0==46 || $0==95 || (command && $0==58)}
        }

        // An undisplayable name can still collide with a visible identifier.
        // Replace each non-ASCII word character (except '-') per UTF-16 code
        // unit, including both halves of a surrogate pair, as in Claude Code.
        private func shadow(_ name:String,hidden:Bool,knownOnly:Bool=false) {
            let units=name.utf16.prefix(102).map { c -> UInt8 in
                if (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) || c==45 {return UInt8(c)}
                return 95
            }
            let normalized=String(decoding:units,as:UTF8.self)
            let encoded=normalized+"__"
            if let split=encoded.range(of:"__") {
                let prefix=String(encoded[..<split.lowerBound])
                if hidden || prefix != normalized {
                    for candidate in [normalized,prefix] where candidate.utf8.count<=100 {
                        let key=Target("mcp",candidate)
                        if !knownOnly || names[key] != nil {ambiguousServers.insert(key)}
                    }
                }
            }
        }

        // Never open another project's paths. Only compare keys that were
        // already present in the one user configuration read by this scan.
        func checkShadows(_ projects:Object)throws {
            for case let project as Object in projects.values {
                try Task.checkCancellation()
                if let definitions=project["mcpServers"] as? Object {
                    for name in definitions.keys {shadow(name,hidden:true,knownOnly:true)}
                }
            }
        }

        private func register(_ kind:String,_ name:String,_ scope:String,fallback:Bool=false) {
            let accepted=valid(name,command:kind=="command") && names.count<4096
            if kind=="mcp" {shadow(name,hidden:!accepted)}
            guard accepted else {skipped+=1; return}
            let item=Definition(kind:kind,name:name,scope:scope,fallback:fallback)
            names[item.target,default:0]+=1
            if (scope=="user")==(project==nil) {items[scope+":"+kind+":"+name]=item}
        }

        func servers(_ config:Any,scope:String) {
            guard let object=config as? Object else {skipped+=1; return}
            guard let field=object["mcpServers"] else {return}
            guard let servers=field as? Object else {skipped+=1; return}
            for (name,settings) in servers {
                guard settings is Object else {skipped+=1; continue}
                register("mcp",name,scope)
            }
        }

        func definitions(_ root:Int32,scope:String)throws {
            for kind in ["agent","command","skill"] {
                try markdown(root,scope:scope,kind:kind,base:".claude/"+kind+"s",parents:[])
            }
        }

        private func markdown(_ root:Int32,scope:String,kind:String,base:String,parents:[String])throws {
            for (name,dir) in try children(root,base) {
                let path=base+"/"+name
                if kind=="skill" {
                    guard dir, let data=try document(root,path+"/SKILL.md") else {continue}
                    register(kind,header(data) ?? name,scope)
                } else if dir {
                    guard parents.count<8 else {skipped+=1; continue}
                    try markdown(root,scope:scope,kind:kind,base:path,parents:parents+[name])
                } else if name.hasSuffix(".md"), let data=try document(root,path) {
                    let stem=String(name.dropLast(3))
                    if kind=="agent" {
                        let alias=header(data)
                        register(kind,alias ?? stem,scope,fallback:alias==nil)
                    } else {
                        register(kind,(parents+[stem]).joined(separator:":"),scope)
                    }
                }
            }
        }

        // Accept simple, top-level scalar names only. Never treat a body
        // paragraph, nested field, or YAML instruction as an identifier.
        private func header(_ data:Data)->String? {
            var text=String(decoding:data,as:UTF8.self)
            if text.first=="\u{feff}" {text.removeFirst()}
            let first=text.prefix(while:{!$0.isNewline})
            guard first.hasPrefix("---"),
                  first.trimmingCharacters(in:.whitespaces)=="---" else {return nil}
            var result:String?
            var remaining=text[first.endIndex...]
            while !remaining.isEmpty {
                let line=remaining.dropFirst().prefix(while:{!$0.isNewline})
                remaining=remaining[line.endIndex...]
                if line.hasPrefix("---"), line.trimmingCharacters(in:.whitespaces)=="---" {return result}
                guard line.hasPrefix("name"), let sep=line.firstIndex(of:":"),
                      line[..<sep].trimmingCharacters(in:.whitespaces)=="name" else {continue}
                guard result==nil else {return ""}
                var value=line[line.index(after:sep)...].trimmingCharacters(in:.whitespaces)
                if let comment=value.range(of:"[ \t]#",options:.regularExpression) {
                    value=String(value[..<comment.lowerBound]).trimmingCharacters(in:.whitespaces)
                }
                if let quote=value.first, quote=="\"" || quote=="'", value.last==quote, value.count>=2 {
                    value=String(value.dropFirst().dropLast())
                }
                result=value
            }
            // An empty identifier fails validation. Only genuinely missing
            // names can use a filename fallback.
            return ""
        }

        func logs(_ root:Int32,from:Date,until:Date,visible:@Sendable (Date)->Bool)throws {
            let base=".claude/projects"
            for (projectFolder,isDir) in try children(root,base) where isDir {
                let folder=base+"/"+projectFolder
                for (name,dir) in try children(root,folder) {
                    let path=folder+"/"+name
                    if dir {
                        let sub=path+"/subagents"
                        for (leaf,nested) in try children(root,sub) where !nested && leaf.hasSuffix(".jsonl") {
                            try transcript(root,sub+"/"+leaf,from:from,until:until,visible:visible)
                        }
                    } else if name.hasSuffix(".jsonl") {
                        try transcript(root,path,from:from,until:until,visible:visible)
                    }
                }
            }
        }

        // Bound memory per line. Once over the limit, discard through the
        // next newline so a suffix cannot be mistaken for a separate message.
        private func transcript(_ root:Int32,_ path:String,from:Date,until:Date,
                                visible:@Sendable (Date)->Bool)throws {
            guard rows>0, events>0 else {skipped+=1; return}
            var file=Evidence(), pending=Data(), ignore=false
            func finish()throws {
                try Task.checkCancellation()
                defer {pending.removeAll(keepingCapacity:true); ignore=false}
                guard !ignore, !pending.isEmpty else {return}
                guard rows>0, events>0 else {skipped+=1; return}
                rows-=1
                try autoreleasepool {
                    try message(pending,from:from,until:until,visible:visible,file:&file)
                }
            }
            let stable=try readFile(root,path,log:true) { data in
                var rest=data[...]
                while !rest.isEmpty {
                    let end=rest.firstIndex(of:10) ?? rest.endIndex
                    if !ignore {
                        if pending.count+rest.distance(from:rest.startIndex,to:end)>8*1024*1024 {
                            ignore=true
                            skipped+=1
                        } else {pending.append(rest[..<end])}
                    }
                    guard end != rest.endIndex else {break}
                    try finish()
                    rest=rest[rest.index(after:end)...]
                }
            }
            if stable {
                try finish()
                evidence.merge(file)
            }
        }

        private let plain=ISO8601DateFormatter()
        private let fractional:ISO8601DateFormatter={
            let iso=ISO8601DateFormatter()
            iso.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
            return iso
        }()

        private let timestampPattern=try! NSRegularExpression(
            pattern:#"^\d{4}-\d\d-\d\dT(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d(?:\.\d{1,9})?(?:Z|[+-]\d\d:\d\d)\z"#)

        private func token(_ value:Any?)->String? {
            guard let s=value as? String, !s.isEmpty, s.utf8.count<=256,
                  !s.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains),
                  !s.unicodeScalars.contains(where:CharacterSet.whitespacesAndNewlines.contains) else {return nil}
            return s
        }

        private func message(_ data:Data,from:Date,until:Date,visible:@Sendable (Date)->Bool,
                             file:inout Evidence)throws {
            if data.allSatisfy({$0==32 || $0==9 || $0==13}) {return}
            guard !data.contains(0), String(data:data,encoding:.utf8) != nil,
                  let row=(try? JSONSerialization.jsonObject(with:data)) as? Object else {skipped+=1; return}
            guard let role=row["type"] as? String, role=="assistant" || role=="user" else {return}
            if role=="user", row["isMeta"] as? Bool==true || row["isCompactSummary"] as? Bool==true {return}
            var missingProject=false
            if let project {
                if let cwd=row["cwd"] as? String, cwd.hasPrefix("/"), cwd.utf8.count<=4096,
                   !cwd.utf8.contains(0), !cwd.split(separator:"/").contains("..") {
                    guard cwd==project || cwd.hasPrefix(project=="/" ? "/":project+"/") else {return}
                } else {missingProject=true}
            }
            guard let stamp=row["timestamp"] as? String, stamp.utf8.count<=40,
                  timestampPattern.firstMatch(in:stamp,range:NSRange(location:0,length:stamp.utf16.count)) != nil,
                  let date=(stamp.contains(".") ? fractional:plain).date(from:stamp) else {skipped+=1; return}
            guard date>=from, date<until, visible(date) else {return}
            guard !missingProject, let session=token(row["sessionId"]), let obj=row["message"] as? Object,
                  let content=obj["content"], obj["role"]==nil || obj["role"] as? String==role else {
                skipped+=1
                return
            }
            if role=="user" {
                guard let command=slash(content) else {return}
                let key=Target("command",command)
                guard names[key] != nil else {return}
                let id=token(row["uuid"]).map{"uuid:"+$0} ?? "time:\(Int64((date.timeIntervalSince1970*1000).rounded())):"+command
                events-=1
                file.record(Event(session:session,id:id),key,date)
                return
            }
            guard let blocks=content as? [Object] else {skipped+=1; return}
            if !evidence.sessions.contains(session), !file.sessions.contains(session),
               file.sessions.count+evidence.sessions.count>=250_000 {skipped+=1; return}
            file.sessions.insert(session)
            for block in blocks where block["type"] as? String=="tool_use" {
                try Task.checkCancellation()
                guard let key=tool(block) else {continue}
                guard let id=token(block["id"]) else {skipped+=1; continue}
                guard events>0 else {skipped+=1; return}
                events-=1
                // Preserve the event identity without retaining the name of
                // an unconfigured target. It may invalidate a copied event.
                file.record(Event(session:session,id:"tool:"+id),names[key]==nil ? .unlisted:key,date)
            }
        }

        private func tool(_ block:Object)->Target? {
            guard let name=block["name"] as? String else {skipped+=1; return nil}
            let input=block["input"] as? Object
            switch name {
            case "Skill":
                let primary=input?["skill"]
                guard let skill=token(primary==nil || primary is NSNull ? input?["name"]:primary) else {skipped+=1; return nil}
                return Target("skill",skill)
            case "Agent","Task":
                guard let value=input?["subagent_type"], !(value is NSNull) else {return nil}
                guard let agent=token(value) else {skipped+=1; return nil}
                return Target("agent",agent)
            default:
                guard name.hasPrefix("mcp__") else {return nil}
                let suffix=name.dropFirst(5)
                guard let delimiter=suffix.range(of:"__"), delimiter.lowerBound != suffix.startIndex,
                      delimiter.upperBound != suffix.endIndex else {skipped+=1; return nil}
                let server=String(suffix[..<delimiter.lowerBound])
                guard valid(server) else {skipped+=1; return nil}
                return Target("mcp",server)
            }
        }

        private func slash(_ content:Any)->String? {
            let raw:String
            if let s=content as? String {raw=s}
            else if let blocks=content as? [Object] {
                guard let first=blocks.first, first["type"] as? String=="text",
                      let s=first["text"] as? String else {return nil}
                raw=s
            } else {skipped+=1; return nil}
            let text=raw.drop(while:\.isWhitespace).prefix(140)
            let start="<command-name>/"
            if text.hasPrefix(start) {
                let name=text.dropFirst(start.count)
                guard let end=name.range(of:"</command-name>") else {return nil}
                return String(name[..<end.lowerBound])
            }
            guard text.hasPrefix("/") else {return nil}
            return String(text.dropFirst().prefix(while:{!$0.isWhitespace}))
        }
    }
}

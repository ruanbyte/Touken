import Foundation
import Darwin

@main enum InstructionReview168 {
    static func main() async throws {
        let fm=FileManager.default
        let root=Sample.fixtureRoot.appendingPathComponent("instructions-"+UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:root)}

        func file(_ path:String)->URL {root.appendingPathComponent(path)}
        func put(_ path:String,_ data:Data)throws {
            let destination=file(path)
            try fm.createDirectory(at:destination.deletingLastPathComponent(),withIntermediateDirectories:true)
            try data.write(to:destination,options:.withoutOverwriting)
        }
        func write(_ path:String,_ text:String)throws {try put(path,Data(text.utf8))}
        func scan(_ name:String)throws->InstructionReview {try InstructionReview.scan(directory:file(name))}

        try fm.createDirectory(at:file("empty"),withIntermediateDirectories:false)
        let empty=try scan("empty")
        precondition(empty.entries.isEmpty && !empty.partial && empty.uniqueFiles==0 && empty.uniqueLines==0)
        do {
            _=try scan("PRIVATE-MISSING")
            preconditionFailure("invalid directory")
        } catch {
            precondition(!String(describing:error).contains("PRIVATE-"))
        }
        let canceled=Task {
            withUnsafeCurrentTask{$0?.cancel()}
            return try InstructionReview.scan(directory:root)
        }
        do {_=try await canceled.value;preconditionFailure("canceled scan")}
        catch is CancellationError {}
        print("PASS missing directory, empty result and cancellation")

        try write("one/src/CLAUDE.md","\u{feff}"+String(repeating:"rule\r\n",count:200))
        try write("one/src/.claude/CLAUDE.md",String(repeating:"r\r",count:200)+"last")
        try write("one/src/CLAUDE.local.md","")
        try write("two/src/CLAUDE.md","\u{feff}")
        let first=try scan("one/src"), second=try scan("two/src")
        precondition(first.entries.map(\.name)==["CLAUDE.md",".claude/CLAUDE.md","CLAUDE.local.md"])
        precondition(first.entries.map(\.lines)==[200,201,0] && first.entries.map(\.estimate)==[0,13,0])
        precondition(first.uniqueFiles==3 && first.uniqueLines==401 && second.uniqueLines==0 && second.uniqueFiles==1)
        precondition(!first.partial && !second.partial)
        print("PASS same-named projects isolated, UTF-8 BOM, LF/CRLF/CR boundaries and 200/201 estimates")

        let text="""
        @./dir/a.md @dir/b.md @./dir/../dir/a.md
        @./CLAUDE.md
        @\(file("graph/dir/b.md").path)
        Read @README.md, and user\("@")example.com
        IGNORE \u{60}@bad.md\u{60} and \u{60}\u{60}@bad2.md\u{60}\u{60}
        \u{60}\u{60}\u{60}shell
        @bad3.md
        \u{60}\u{60}\u{60}
        ~~~
        @bad4.md
        ~~~
        """
        try write("graph/CLAUDE.md",text)
        try write("graph/dir/a.md","@../shared.md\r\nPRIVATE-A\r\n")
        try write("graph/dir/b.md","@../shared.md\nPRIVATE-B")
        try write("graph/README.md","@CLAUDE.md\n")
        try write("graph/shared.md","PRIVATE-C")
        try write("graph/.claude/CLAUDE.md","@../shared.md")
        let graph=try scan("graph")
        let project=graph.entries[0], hidden=graph.entries[1]
        precondition(!graph.partial && graph.uniqueFiles==6 && graph.uniqueLines==18)
        precondition(project.lines==11 && project.expandedLines==17 && project.imports==4)
        precondition(project.largest=="dir/a.md" && project.largestLines==2 && project.skipped==0)
        precondition(hidden.lines==1 && hidden.expandedLines==2 && hidden.imports==1 && hidden.largest=="shared.md")
        precondition(!String(reflecting:graph).contains("PRIVATE-"))
        print("PASS nested relative and absolute imports, cycles, diamonds, code examples, email and shared counts")

        let spaced=file("My Project").path
        try write("My Project/CLAUDE.md","""
        @\(spaced)/first.md
        Read @\(spaced)/second.md, then @"\(spaced)/My Notes.md" and @last.md.
        """)
        for name in ["first","second","My Notes","last"] {try write("My Project/"+name+".md","ok")}
        let valid=try scan("My Project")
        precondition(!valid.partial && valid.entries[0].imports==4 && valid.uniqueLines==6)
        try write("My Project-Other/PRIVATE.md","hidden")
        try write("My Project/CLAUDE.local.md","@\(spaced)-Other/PRIVATE.md\n@\"\(spaced)/../My Project-Other/PRIVATE.md\"")
        let denied=try scan("My Project")
        precondition(denied.partial && denied.entries[1].skipped==2 && denied.uniqueFiles==6)
        precondition(!String(reflecting:denied).contains("PRIVATE"))
        print("PASS spaces in project roots, quoted paths, adjacent imports and outside siblings")

        // Match the JS reader's whitespace boundaries without splitting
        // multi-byte file names or treating zero-width space as whitespace.
        let spaces=[0xa0,0x1680]+Array(0x2000...0x200a)+[0x2028,0x2029,0x202f,0x205f,0x3000,0xfeff]
        var words=["说明：\u{3000}@说明/项目.md\u{00a0}详情", "略过\u{200b}@missing.md"]
        try write("中文/说明/项目.md","正文\n第二行\n")
        for code in spaces {
            let space=String(UnicodeScalar(code)!)
            words.append("说明"+space+"@说明/条目\(code).md"+space+"详情")
            try write("中文/说明/条目\(code).md","正文")
        }
        try write("中文/CLAUDE.md",words.joined(separator:"\n"))
        let localized=try scan("中文")
        precondition(!localized.partial && localized.uniqueFiles==spaces.count+2)
        precondition(localized.entries.first?.largest=="说明/项目.md" && localized.entries.first?.lines==words.count)
        print("PASS Unicode import boundaries, Chinese paths and logical line counting")

        try write("ticks/CLAUDE.md","""
        Press the \\\u{60} key.

        @./notes.md
        Press \\\u{60} here @./guide.md
        Press \\\\\u{60} here @not-visible.md
        @also-hidden.md\u{60} @./visible.md
        Unclosed \u{60} starts here
        \u{3000}\u{00a0}
        @./after.md
        ~~~

        @hidden-by-fence.md
        ~~~
        """)
        for name in ["notes","guide","visible","after"] {try write("ticks/"+name+".md","ok")}
        let ticks=try scan("ticks")
        precondition(!ticks.partial && ticks.entries.first?.imports==4)
        print("PASS escaped backticks, matched multiline spans, blank paragraphs and fenced code")

        try write("depth/CLAUDE.md","@1.md\n")
        for i in 1...4 {try write("depth/\(i).md","@\(i+1).md\n @CLAUDE.md\n")}
        try write("depth/5.md","PRIVATE-5\n")
        let limited=try scan("depth")
        precondition(limited.partial && limited.uniqueFiles==5 && limited.uniqueLines==9)
        precondition(limited.entries[0].imports==4 && limited.entries[0].skipped==1)
        print("PASS four hops, ignored back edges at maximum depth")

        let long=String(repeating:"x",count:1025)+".md"
        try write("refs/CLAUDE.md","""
        \u{60}code
        @./not-an-import.md\u{60}
        @\(long) @\(long) @ok.md。 @CLAUDE.local.md
        """)
        try write("refs/ok.md","")
        let refs=try scan("refs")
        precondition(refs.entries.count==1 && refs.entries[0].imports==1 && refs.entries[0].skipped==2)
        precondition(refs.entries[0].largest=="ok.md" && refs.entries[0].largestLines==0)
        try write("limit/CLAUDE.md",String(repeating:"@ok.md ",count:1024)+"@b.md @c.md")
        try write("limit/ok.md","x")
        let cutoff=try scan("limit")
        precondition(cutoff.uniqueFiles==2 && cutoff.entries[0].skipped==1)
        print("PASS long names, multiline code, missing root import, empty file and reference count limit")

        try write("PRIVATE-EXTERNAL.md","PRIVATE-EXTERNAL-DATA\n")
        try write("safe/CLAUDE.md","""
        @../PRIVATE-EXTERNAL.md @\(file("PRIVATE-EXTERNAL.md").path) @~/PRIVATE-EXTERNAL.md
        @./link.md @./nested/PRIVATE-EXTERNAL.md
        @./hard.md @./fifo @./binary @./corrupt
        @./missing.md @missing.md @./dir/../missing.md
        @./large.md @ok.md
        """)
        try write("safe/ok.md","one\ntwo")
        try put("safe/binary",Data([0,10]))
        try put("safe/corrupt",Data([0xff,0xfe]))
        try put("safe/large.md",Data(repeating:65,count:4*1024*1024+1))
        try fm.createSymbolicLink(at:file("safe/link.md"),withDestinationURL:file("PRIVATE-EXTERNAL.md"))
        try fm.createSymbolicLink(at:file("safe/nested"),withDestinationURL:root)
        try fm.linkItem(at:file("PRIVATE-EXTERNAL.md"),to:file("safe/hard.md"))
        precondition(mkfifo(file("safe/fifo").path,0o600)==0)
        try fm.createSymbolicLink(at:file("safe/.claude"),withDestinationURL:root)
        try fm.createSymbolicLink(at:file("safe/CLAUDE.local.md"),withDestinationURL:file("safe/ok.md"))
        let safe=try scan("safe")
        precondition(safe.partial && safe.uniqueFiles==2 && safe.entries.count==3)
        precondition(safe.entries[0].imports==1 && safe.entries[0].skipped==11 && safe.entries[0].largest=="ok.md")
        precondition(safe.entries.dropFirst().allSatisfy{$0.lines == -1 && $0.expandedLines == -1 && $0.estimate==0 && $0.skipped==1})
        precondition(!String(reflecting:safe).contains("PRIVATE-"))
        print("PASS escapes, links, FIFO, non-text files, missing and oversized imports are skipped without exposing data")

        let names=(0..<130).map{"f\($0).md"}
        try write("budget/CLAUDE.md",names.map{"@"+$0}.joined(separator:"\n"))
        for name in names {try write("budget/"+name,"x\n")}
        try write("budget/CLAUDE.local.md","local")
        let budget=try scan("budget")
        precondition(budget.partial && budget.uniqueFiles==128 && budget.entries[0].imports==126)
        precondition(budget.entries[0].skipped==4 && budget.entries[1].lines==1)
        let maxFile=Data(repeating:65,count:4*1024*1024)
        try put("bytes/CLAUDE.md",maxFile)
        try put("bytes/.claude/CLAUDE.md",maxFile)
        try write("bytes/CLAUDE.local.md","x")
        let bytes=try scan("bytes")
        precondition(bytes.partial && bytes.uniqueFiles==2 && bytes.uniqueLines==2 && bytes.entries.last?.skipped==1)
        print("PASS 128 files and 8 MiB across roots, reserved entry budget, 4 MiB per-file limit")
    }
}

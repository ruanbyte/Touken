import Foundation
import Darwin
import Observation
import UsageCore

// A one-shot, in-memory projection. No path, branch, commit, or PR number
// enters the main ledger, preferences, exported activity or shared reports.
struct GitReview:Decodable,Sendable {
    let total:Int?, count:Int, incomplete:Bool, partialHistory:Bool, sessionOnly:Int
    let branches:[Row], commits:[Row], outputs:[Row], worktrees:[Row]
    struct Row:Decodable,Sendable {
        let name:String?, total:Int?, count:Int
        let state:String?, change:String?, related:String?, pullHeads:[Int]?
        let branches:[Row]?, calls:Int?, sessions:Int?, withoutSession:Int?
        let first:String?, last:String?, input:Int?, cacheRead:Int?, cacheWrite:Int?, output:Int?
    }
}

private struct GitRequest:Encodable,Sendable {
    struct Gap:Encodable {let tool:String, from:Int, until:Int}
    let repo:String, worktrees:[String], base:String?, pullRefs:Bool
    let tools:[String], from:Int, until:Int, exclusions:[Gap], net:Bool
}

private struct GitReply:Decodable,Sendable {
    let state:String
    var report:GitReview?
    var message:String {
        switch state {
        case "runtime":return L("需要官方签名的 Node.js 24.2 或更高版本。","Install the official signed build of Node.js 24.2 or later.")
        case "repository":return L("无法核对本机仓库。请选择含 .git 目录的主工作树，确认附加工作树属于同一仓库，且本机 Git 可用。","Can’t check this repository. Choose the main worktree containing .git, confirm all worktrees belong to it, and make sure Git is available.")
        case "base":return L("未找到有效的本地基准分支。请核对分支名，或留空后重试。","No matching local base branch. Check the branch name or leave it blank.")
        case "oversize":return L("结果过多，请缩短时间范围或减少工作树。","Too many results. Shorten the date range or select fewer worktrees.")
        case "invalid":return L("请检查目录、工具和时间范围。","Check the folder, tools, and date range.")
        case "timeout":return L("读取超时。请减少本次选择的工具后重试。","The scan timed out. Try fewer tools.")
        default:return L("未能完成检查。请确认本机 Git 和 Node.js 可用，所选目录仍可访问。","Make sure Git and Node.js are available and the selected folder is still accessible.")
        }
    }
}

extension ClaudeSetup {
    // Foundation can shorten /private/tmp to /tmp even when the supplied
    // path has no links. Check every component at open time instead.
    static func safeGitModule(_ file:URL)->Bool {
        let fd=open(file.path,O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else {return false}
        defer {close(fd)}
        var st=stat()
        return fstat(fd,&st)==0 && st.st_mode & S_IFMT==S_IFREG && st.st_mode & 0o022==0 &&
               (st.st_uid==geteuid() || st.st_uid==0)
    }
}

private extension ClaudeSetup {
    // Quota and settings bridges use short, fixed-size replies. A Git
    // report may exceed a pipe's capacity in either direction. Pump both
    // pipes while the child is running, with bounded memory and cancellation.
    func inspectGit(_ request:GitRequest) async throws -> GitReply {
        let root=resources.deletingLastPathComponent()
        let paths=["git/native","git/index","git/evidence","git/repository","readers/core",
                   "readers/logs","insights/index","insights/capture","report","language"]
        for relative in paths {
            let file=root.appendingPathComponent(relative+".mjs")
            guard Self.safeGitModule(file) else {return GitReply(state:"unavailable")}
        }
        guard let node=runtime() else {return GitReply(state:"runtime")}
        let limit=2*1024*1024, payload=try JSONEncoder().encode(request)
        guard payload.count<=limit else {return GitReply(state:"oversize")}
        let job=Process(), input=Pipe(), output=Pipe()
        job.executableURL=node
        job.arguments=[root.appendingPathComponent("git/native.mjs").path]
        job.currentDirectoryURL=root
        job.environment=["HOME":home.path,"PATH":"/usr/bin:/bin","LANG":"en_US.UTF-8","TOUKEN_LANGUAGE":AppLanguage.active.rawValue]
        job.standardInput=input
        job.standardOutput=output
        job.standardError=FileHandle.nullDevice
        let writer=input.fileHandleForWriting, reader=output.fileHandleForReading
        let src=reader.fileDescriptor, dst=writer.fileDescriptor
        guard fcntl(dst,F_SETNOSIGPIPE,1)==0,fcntl(dst,F_SETFL,O_NONBLOCK)==0,
              fcntl(src,F_SETFL,O_NONBLOCK)==0 else {return GitReply(state:"unavailable")}
        try Task.checkCancellation()
        try job.run()
        defer {
            if job.isRunning {job.terminate()}
            try? writer.close()
            try? reader.close()
        }
        var data=Data(), buffer=[UInt8](repeating:0,count:32768)
        var sent=0, eof=false
        let deadline=ContinuousClock.now.advanced(by:.seconds(60))
        while !eof || job.isRunning {
            try Task.checkCancellation()
            guard ContinuousClock.now<deadline else {return GitReply(state:"timeout")}
            if sent<payload.count {
                let n=payload.withUnsafeBytes{Darwin.write(dst,$0.baseAddress!.advanced(by:sent),payload.count-sent)}
                if n>0 {
                    sent+=n
                    if sent==payload.count {try writer.close()}
                    continue
                }
                if n<0 && errno != EAGAIN && errno != EINTR {return GitReply(state:"unavailable")}
            }
            if !eof {
                let n=Darwin.read(src,&buffer,buffer.count)
                if n>0 {
                    guard n<=limit-data.count else {return GitReply(state:"oversize")}
                    data.append(contentsOf:buffer.prefix(n))
                    continue
                }
                if n==0 {eof=true}
                else if errno != EAGAIN && errno != EINTR {return GitReply(state:"unavailable")}
            }
            try await Task.sleep(for:.milliseconds(20))
        }
        guard job.terminationReason == .exit,job.terminationStatus==0 else {return GitReply(state:"unavailable")}
        return try JSONDecoder().decode(GitReply.self,from:data)
    }
}

@Observable final class GitInspection {
    private(set) var review:GitReview?
    private(set) var error:String?
    private(set) var busy=false
    @ObservationIgnored private var worker:Task<Void,Never>?
    @ObservationIgnored private var generation=UUID()
    #if CANDIDATE_TEST
    var setup:ClaudeSetup?
    #else
    private var setup:ClaudeSetup? {ClaudeSetup.application}
    #endif

    func clear() {
        generation=UUID()
        worker?.cancel()
        worker=nil; busy=false; review=nil; error=nil
    }

    private static let sources=[("codex",Provider.codex.rawValue),("claude",Provider.claude.rawValue)]
    @MainActor static func available(_ model:Model)->[String] {
        guard !model.readingBlocked,!model.clearing,model.rules.allSuspended==nil else {return []}
        return sources.compactMap {key,name in
            guard !model.paused.contains(name),model.rules.pausedSince[name]==nil,
                  let r=model.snapshot.readings.first(where:{$0.tool==name}),!r.unavailable else {return nil}
            return key
        }
    }
    @MainActor static func blocked(_ model:Model)->String? {
        if model.privacy {return L("已隐藏项目名。关闭「隐藏项目名」后才能查看分支与提交。","Turn off Hide Project Names to see branches and commits.")}
        if model.readingBlocked || model.clearing {return L("暂时无法读取记录。请检查「设置」中的数据状态。","Records are unavailable. Check data status in Settings.")}
        if available(model).isEmpty {return L("需要可读取的 Codex 或 Claude Code 会话。请在「设置 → 工具与账户」中检查连接。","Connect Codex or Claude Code in Settings → Tools & Accounts to read session logs.")}
        return nil
    }
    @MainActor func start(_ model:Model,repo:URL,worktrees:[URL],base:String,pullRefs:Bool,
                          tools:[String],days:Int,net:Bool) {
        clear()
        let selection=Set(tools)
        guard Self.blocked(model)==nil,model.analyzesTurns,!selection.isEmpty,selection.count==tools.count,
              selection.isSubset(of:Self.available(model)),[7,30,90].contains(days),
              repo.isFileURL,worktrees.count<=32,worktrees.allSatisfy(\.isFileURL),let setup else {return}
        let id=generation, epoch=model.ui.privacyEpoch, rules=model.rules
        let cutoff=Int(Date().timeIntervalSince1970*1000), from=cutoff-days*86_400_000
        var gaps=[GitRequest.Gap]()
        for (tool,name) in Self.sources where selection.contains(tool) {
            for gap in rules.exclusions where gap.tool==nil || gap.tool==name {
                // This independent scan does not possess ledger IDs. Omit the
                // uncertain boundary second rather than reintroduce paused usage.
                let start=max(from,Int(floor(gap.coverageStart.timeIntervalSince1970*1000)))
                let end=min(cutoff,Int(ceil(gap.end.timeIntervalSince1970*1000)))
                if start<end {gaps.append(.init(tool:tool,from:start,until:end))}
            }
        }
        let ref=base.trimmingCharacters(in:.whitespacesAndNewlines)
        let request=GitRequest(repo:repo.path,worktrees:worktrees.map(\.path),base:ref.isEmpty ? nil:ref,pullRefs:pullRefs,
                               tools:tools,from:from,until:cutoff,exclusions:gaps,net:net)
        busy=true
        worker=Task { [weak self,weak model] in
            let scoped=([repo]+worktrees).filter{$0.startAccessingSecurityScopedResource()}
            defer {for url in scoped {url.stopAccessingSecurityScopedResource()}}
            let response=try? await setup.inspectGit(request)
            guard let self,generation==id,!Task.isCancelled else {return}
            guard let model,model.ui.privacyEpoch==epoch,model.rules==rules,model.analyzesTurns,
                  Self.blocked(model)==nil,selection.isSubset(of:Self.available(model)) else {clear();return}
            busy=false
            worker=nil
            if response?.state=="ok",let value=response?.report {review=value}
            else {error=(response ?? GitReply(state:"unavailable")).message}
        }
    }
}

import Foundation
import Darwin
import UsageCore

enum PairSource:Sendable {
    case tools([String])
    case file(URL)
}

// Opening a sheet sets an upper bound, not a request to read every tool.
// Recheck the exact source captured at preview time, never a filtered subset.
struct SyncToolScope {
    let tools:[String]
    init(_ candidates:[String],current:[String]?) {
        let readable=Set(current ?? candidates)
        tools=candidates.filter{readable.contains($0) && PairProgress.providers[$0] != nil}
    }
    func allows(_ source:PairSource?)->Bool {
        switch source {
        case nil:return true
        case .file(let url):return url.isFileURL
        case .tools(let ids):return !ids.isEmpty && Set(ids).count==ids.count && Set(ids).isSubset(of:tools)
        }
    }
}

struct SnapshotDetails:Decodable,Equatable,Sendable {
    let first:String?,last:String?,tools:[String]
    var description:String {
        let names=tools.compactMap{PairProgress.providers[$0]?.rawValue}
        guard let first,let last,!names.isEmpty,names.count==tools.count,
              TeamReview.midnight(first) != nil,TeamReview.midnight(last) != nil,first<=last else {
            return L("暂无可核实的用量记录","No verifiable usage records")
        }
        let dates=first==last ? first:first+" – "+last
        return dates+" UTC · "+names.joined(separator:L("、",", "))
    }
}

struct PairStep:Decodable,Sendable {
    let state:String
    var role:String?,total:Int?,count:Int?,uncertain:Int?,incomplete:Bool?,hosts:[String]?,port:Int?
    var details:SnapshotDetails?
}

extension Model {
    @MainActor var pairTools:[String] {
        clearing ? []:syncEligibleTools
    }
    // Maintenance blocks new transfers. Only a change in read access can
    // invalidate an existing grant, including while maintenance is running.
    @MainActor var syncEligibleTools:[String] {
        guard connected,!readingBlocked,rules.allSuspended==nil else {return []}
        let ids=Dictionary(uniqueKeysWithValues:PairProgress.providers.map{($0.value,$0.key)})
        return Provider.quickConnections.compactMap {provider -> String? in
            let tool=provider.rawValue
            guard !paused.contains(tool),rules.pausedSince[tool]==nil,
                  !rules.exclusions.contains(where:{$0.tool==nil || $0.tool==tool}),
                  snapshot.readings.contains(where:{$0.tool==tool && !$0.unavailable}) else {return nil}
            return ids[provider]
        }
    }
}

// A transfer has one worker and one preview. The only second message it
// accepts is the user's approval of the already frozen aggregate.
final class PairTransfer:@unchecked Sendable {
    private let setup:ClaudeSetup
    private let folder:URL,identity:String,role:String
    let tools:[String]
    private let lock=NSLock()
    private var worker:Worker?
    init(setup:ClaudeSetup,folder:URL,identity:String,role:String,tools:[String]) {
        self.setup=setup;self.folder=folder;self.identity=identity;self.role=role;self.tools=tools
    }
    func begin(_ source:PairSource)->AsyncStream<PairStep> {
        stop()
        let (stream,output)=AsyncStream<PairStep>.makeStream()
        struct Request:Encodable {
            let folder:String,identity:String,action="preview"
            var file:String?,tools:[String]?
        }
        var request=Request(folder:folder.path,identity:identity)
        switch source {
        case let .tools(list):
            if !list.isEmpty,Set(list).count==list.count,Set(list).isSubset(of:tools) {request.tools=list}
        case let .file(url):
            if url.isFileURL {request.file=url.path}
        }
        guard (request.file != nil || request.tools != nil),folder.isFileURL,
              identity.wholeMatch(of:#/[a-f0-9]{64}/#) != nil, role=="server" || role=="client",
              let payload=try? JSONEncoder().encode(request),payload.count<=4096 else {
            output.yield(PairStep(state:"invalid"));output.finish()
            return stream
        }
        let task=Worker(output:output,role:role)
        lock.withLock{worker=task}
        output.onTermination={ [weak task] _ in task?.cancel() }
        DispatchQueue.global(qos:.userInitiated).async { [setup] in task.run(setup,payload) }
        return stream
    }
    func start(_ host:String,_ port:Int) {lock.withLock{worker}?.approve(host,port)}
    func stop() {
        let old=lock.withLock{let old=worker;worker=nil;return old}
        old?.cancel()
    }
    deinit {stop()}

    private final class Worker:@unchecked Sendable {
        let output:AsyncStream<PairStep>.Continuation
        let role:String
        let process=Process(),input=Pipe(),pipe=Pipe()
        let lock=NSLock()
        enum Phase {case preparing,ready,sending,listening,finished}
        var phase=Phase.preparing
        var addresses=[String]()
        init(output:AsyncStream<PairStep>.Continuation,role:String) {
            self.output=output;self.role=role
        }
        func cancel() {finish(nil)}
        private func finish(_ final:PairStep?) {
            let done=lock.withLock{
                guard phase != .finished else {return false}
                phase = .finished
                try? input.fileHandleForWriting.close()
                if final?.state != "synced",process.isRunning {process.terminate()}
                return true
            }
            if done {
                if let final {output.yield(final)}
                output.finish()
            }
        }
        func approve(_ host:String,_ port:Int) {
            struct Approval:Encodable {let action="start",host:String,port:Int}
            do {
                try lock.withLock {
                    guard phase == .ready else {return}
                    let loopback:Bool
                    #if CANDIDATE_TEST
                    loopback=host=="127.0.0.1"
                    #else
                    loopback=false
                    #endif
                    guard loopback || PairProgress.privateIP(host),
                          (1...65535).contains(port) || (loopback && role=="server" && port==0),
                          loopback || role=="client" || addresses.contains(host) else {throw ClaudeSetup.State.invalid}
                    phase = .sending
                    let data=try JSONEncoder().encode(Approval(host:host,port:port))
                    try input.fileHandleForWriting.write(contentsOf:data+Data([10]))
                }
            } catch {finish(PairStep(state:"failed"))}
        }
        private func receive(_ step:PairStep) throws -> Bool {
            let terminal=try lock.withLock {
                if phase == .finished {return true}
                switch step.state {
                case "ready":
                    guard phase == .preparing,role==step.role,let n=step.count,n>0,n<=240000,
                          let total=step.total,let unknown=step.uncertain,unknown>=0,unknown<=total,
                          step.incomplete != nil else {throw ClaudeSetup.State.invalid}
                    addresses=step.hosts ?? []
                    phase = .ready
                case "listening":
                    guard phase == .sending,role=="server",let port=step.port,(1...65535).contains(port)
                        else {throw ClaudeSetup.State.invalid}
                    phase = .listening
                case "synced":
                    guard role=="server" ? phase == .listening:phase == .sending else {throw ClaudeSetup.State.invalid}
                    return true
                case "failed","older","unavailable","invalid","empty","expired","changed","runtime":return true
                default:throw ClaudeSetup.State.invalid
                }
                return false
            }
            if terminal {finish(step)} else {output.yield(step)}
            return terminal
        }
        func run(_ setup:ClaudeSetup,_ payload:Data) {
            defer {
                if process.processIdentifier>0 {process.waitUntilExit()}
                try? pipe.fileHandleForReading.close()
            }
            do {
                let directory=setup.resources.deletingLastPathComponent().appendingPathComponent("peers")
                let scripts=["transfer","ledger","summary","index"].map{directory.appendingPathComponent($0+".mjs")}
                process.executableURL=try setup.checkedRuntime(scripts)
                process.currentDirectoryURL=directory
                process.arguments=[scripts[0].path]
                process.standardInput=input;process.standardOutput=pipe;process.standardError=FileHandle.nullDevice
                process.environment=["HOME":setup.home.path,"PATH":"/usr/bin:/bin","LANG":"en_US.UTF-8","TOUKEN_LANGUAGE":AppLanguage.active.rawValue]
                guard fcntl(input.fileHandleForWriting.fileDescriptor,F_SETNOSIGPIPE,1)==0 else {throw ClaudeSetup.State.invalid}
                try lock.withLock {
                    guard phase != .finished else {throw CancellationError()}
                    try process.run()
                    try input.fileHandleForWriting.write(contentsOf:payload+Data([10]))
                }
                // Give scanning its own deadline. Confirmation and listening
                // have separate timeouts enforced by the helper.
                DispatchQueue.global().asyncAfter(deadline:.now()+90) { [weak self] in
                    if let self,self.lock.withLock({self.phase == .preparing}) {self.finish(PairStep(state:"expired"))}
                }
                var pending=Data()
                while true {
                    let bytes=pipe.fileHandleForReading.availableData
                    guard !bytes.isEmpty,pending.count+bytes.count<=16384 else {break}
                    pending.append(bytes)
                    while let end=pending.firstIndex(of:10) {
                        let step=try JSONDecoder().decode(PairStep.self,from:pending[..<end])
                        pending.removeSubrange(...end)
                        if try receive(step) {return}
                    }
                }
                finish(PairStep(state:"unavailable"))
            } catch ClaudeSetup.State.runtime {finish(PairStep(state:"runtime"))}
            catch {finish(PairStep(state:"unavailable"))}
        }
    }
}

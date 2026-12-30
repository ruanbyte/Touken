import Foundation
import Darwin
import Security

/// Only "commit" can change a setting. Its ticket binds the exact original
/// bytes, permissions, generated command, collector and any protection layer.
struct ClaudeSetup:Sendable {
    struct Plan:Decodable,Identifiable,Sendable {
        enum Action:String,Decodable,Sendable {case apply, undo}
        let action:Action
        let confirm:String
        let existing:Bool
        let protection:Bool
        let combined:Bool
        var id:String {confirm}
    }
    enum State:String,Decodable,Sendable,Error {
        case allowed,invalidCode
        case absent, paused, preview, connected, applied, restored, retained
        case busy, changed, conflict, damaged, unsafe, custom, restricted, barrier
        case configDir, invalidSettings, invalid, runtime, unavailable
    }
    struct Reply:Decodable,Sendable {
        let state:State
        let plan:Plan?
        let sample:ClaudeStatus?
        init(_ state:State) {self.state=state;plan=nil;sample=nil}
    }
    let home:URL
    let resources:URL
    let customDirectory:String?

    init(home:URL,resources:URL,customDirectory:String?=nil) {
        self.home=home
        self.resources=resources
        self.customDirectory=customDirectory
    }
    static var application:Self? {
        #if CANDIDATE_TEST
        return nil // Tests must opt into a synthetic home explicitly.
        #else
        guard let folder=Bundle.main.resourceURL else {return nil}
        return Self(home:FileManager.default.homeDirectoryForCurrentUser,
                    resources:folder.appendingPathComponent("claude"),
                    customDirectory:ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"])
        #endif
    }

    // A project, shell profile or package-manager shim must not choose which
    // executable will see Claude's status line. Do not contact a signing server.
    static func trusted(_ target:URL)->Bool {
        guard target.lastPathComponent=="node",CLIPaths.safe(target),
              target.resolvingSymlinksInPath().path==target.path else {return false}
        let rule=#"anchor apple generic and identifier "node" and certificate leaf[subject.OU] = "HX7739G8FX""#
        var code:SecStaticCode?, requirement:SecRequirement?
        guard SecStaticCodeCreateWithPath(target as CFURL,[],&code)==errSecSuccess,let code,
              SecRequirementCreateWithString(rule as CFString,[],&requirement)==errSecSuccess,let requirement else {return false}
        return SecStaticCodeCheckValidity(code,.noNetworkAccess,requirement)==errSecSuccess
    }
    func runtime()->URL? {
        let standard=URL(fileURLWithPath:"/usr/local/bin/node")
        if Self.trusted(standard) {return standard}
        let candidates=CLIPaths.bins(home:home).map{$0.appendingPathComponent("node").resolvingSymlinksInPath()}
        return candidates.first(where:Self.trusted)
    }

    // Do not open Claude settings for discovery. A missing setup directory
    // means there is nothing for us to read until the user requests a preview.
    enum Bridge:String {
        case quota="claude-setup", protection="protect-global", defaults="model-defaults", retention="retention"
    }
    func recorded(_ bridge:Bridge = .quota)->Bool {
        let fd=open(home.appendingPathComponent(".token-preview").path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd>=0 else {return false}
        defer {close(fd)}
        var info=stat()
        return fstatat(fd,bridge.rawValue,&info,AT_SYMLINK_NOFOLLOW)==0
    }
    func status(enabled:Bool) async -> Reply {
        guard recorded() else {return Reply(.absent)}
        guard enabled else {return Reply(.paused)}
        return await run(["status"])
    }
    func preview(enabled:Bool) async -> Reply {
        guard enabled || recorded() else {return Reply(.paused)}
        let result=await run(["preview"])
        if !enabled && result.plan?.action == .apply {return Reply(.paused)}
        return result
    }
    func commit(_ plan:Plan,enabled:Bool) async -> Reply {
        guard enabled || plan.action == .undo else {return Reply(.paused)}
        guard plan.confirm.wholeMatch(of:#/[a-f0-9]{64}/#) != nil else {return Reply(.invalid)}
        return await run([plan.action.rawValue,plan.confirm])
    }

    private func run(_ arguments:[String]) async -> Reply {
        do {return try await invoke(.quota,arguments)}
        catch let state as State {return Reply(state)}
        catch {return Reply(.unavailable)}
    }

    private func invoke<R:Decodable & Sendable>(_ bridge:Bridge,_ arguments:[String],code:String?=nil) async throws -> R {
        let data:Data
        if let operation=arguments.first,["apply","undo","allow-once"].contains(operation) {
            // Closing the SwiftUI sheet must not cancel a confirmed write.
            try Task.checkCancellation()
            data=try await Task.detached {try await execute(bridge,arguments,code:code)}.value
        } else {data=try await execute(bridge,arguments,code:nil)}
        return try JSONDecoder().decode(R.self,from:data)
    }

    private func execute(_ bridge:Bridge,_ arguments:[String],code:String?) async throws -> Data {
        if let customDirectory,!customDirectory.isEmpty,customDirectory != home.appendingPathComponent(".claude").path {
            throw State.configDir
        }
        let directory=bridge == .quota ? resources:resources.deletingLastPathComponent().appendingPathComponent("protect")
        var scripts=["native.mjs","index.mjs","collector.mjs","lock.mjs"].map { resources.appendingPathComponent($0) }
        if bridge == .protection {
            scripts += ["native.mjs","index.mjs","runner.mjs"].map { directory.appendingPathComponent($0) }
        }
        var input:Data?
        if let code {
            guard bridge == .protection, arguments == ["allow-once"],code.wholeMatch(of:#/[a-f0-9]{24}/#) != nil else {throw State.invalidCode}
            input=Data(code.utf8)
        }
        return try await launch(directory,scripts:scripts,arguments:arguments,payload:input)
    }

    func projectDefault(_ request:ModelDefaultRequest,enabled:Bool) async -> ModelDefaultResult {
        if !enabled && (request.action == .apply || request.action == .preview) {return .init(.paused)}
        do {return try await settingsRequest(request,entry:"native.mjs",write:request.action == .apply || request.action == .undo)}
        catch State.runtime {return .init(.runtime)}
        catch State.invalid {return .init(.invalid)}
        catch {return .init(.unavailable)}
    }

    func retention(_ request:RetentionRequest,enabled:Bool) async -> RetentionResult {
        if !enabled && (request.action == .apply || request.action == .preview) {return .init(.paused)}
        do {return try await settingsRequest(request,entry:"retention-native.mjs",write:request.action == .apply || request.action == .undo)}
        catch State.runtime {return .init(.runtime)}
        catch {return .init(.unavailable)}
    }

    private func settingsRequest<T:Encodable,R:Decodable>(_ request:T,entry:String,write:Bool) async throws -> R {
        let directory=resources.deletingLastPathComponent().appendingPathComponent("defaults")
        let scripts=[entry,"index.mjs","settings.mjs"].map {directory.appendingPathComponent($0)} + [resources.appendingPathComponent("lock.mjs")]
        let input=try JSONEncoder().encode(request)
        guard input.count<=4096 else {throw State.invalid}
        let data:Data
        if write {
            try Task.checkCancellation()
            data=try await Task.detached {try await launch(directory,scripts:scripts,arguments:[],payload:input,entry:entry)}.value
        } else {data=try await launch(directory,scripts:scripts,arguments:[],payload:input,entry:entry)}
        return try JSONDecoder().decode(R.self,from:data)
    }

    func pairReading(_ folder:URL,_ confirm:String?) async -> PairReading {
        guard let request=PairRequest(folder:folder,confirm:confirm),
              let input=try? JSONEncoder().encode(request),input.count<=4096 else {return PairReading(state:.unavailable)}
        let directory=resources.deletingLastPathComponent().appendingPathComponent("peers")
        let scripts=["native","ledger","summary","presentation"].map{directory.appendingPathComponent($0+".mjs")}
        do {
            try Task.checkCancellation()
            let data:Data
            if confirm != nil {
                data=try await Task.detached {try await launch(directory,scripts:scripts,arguments:[],payload:input)}.value
            } else {
                data=try await launch(directory,scripts:scripts,arguments:[],payload:input)
            }
            let value=try JSONDecoder().decode(PairReading.self,from:data)
            if value.state == .paired {
                guard confirm==nil,value.identity?.wholeMatch(of:#/[a-f0-9]{64}/#) != nil,
                      value.role=="server" || value.role=="client" else {return PairReading(state:.unavailable)}
            }
            return value
        } catch State.runtime {return PairReading(state:.runtime)}
        catch {return PairReading(state:.unavailable)}
    }

    // Inspect only the file the user picked. Use the same normalizer and
    // source checks as the native review. No pair or team grant is needed.
    func inspectSnapshot(_ url:URL) async -> SnapshotDetails? {
        let directory=resources.deletingLastPathComponent().appendingPathComponent("peers")
        let scripts=["native","summary"].map{directory.appendingPathComponent($0+".mjs")}
            + [directory.deletingLastPathComponent().appendingPathComponent("report.mjs")]
        guard url.isFileURL,let input=try? JSONEncoder().encode(["action":"inspect","file":url.path]),
              input.count<=4096,let data=try? await launch(directory,scripts:scripts,arguments:[],payload:input) else {return nil}
        return try? JSONDecoder().decode(SnapshotDetails.self,from:data)
    }

    func enrollPair(_ request:PairEnrollment) async -> PairEnrollment.Result {
        let directory=resources.deletingLastPathComponent().appendingPathComponent("peers")
        let scripts=["enroll","ledger","summary"].map{directory.appendingPathComponent($0+".mjs")}
        do {
            let payload=try JSONEncoder().encode(request)
            guard payload.count<=4096 else {return .init(state:"invalid")}
            try Task.checkCancellation()
            let data=try await Task.detached {
                try await launch(directory,scripts:scripts,arguments:[],payload:payload,entry:"enroll.mjs")
            }.value
            let result=try JSONDecoder().decode(PairEnrollment.Result.self,from:data)
            if result.state=="paired" {
                guard result.role==(request.action == "create" ? "server":"client"),
                      result.identity?.wholeMatch(of:#/[a-f0-9]{64}/#) != nil else {return .init(state:"unavailable")}
            }
            return result
        } catch State.runtime {return .init(state:"runtime")}
        catch {return .init(state:"unavailable")}
    }

    func checkedRuntime(_ scripts:[URL])throws -> URL {
        // The bridges import this shared module from the bundle's resource root.
        let language=resources.deletingLastPathComponent().appendingPathComponent("language.mjs")
        for url in scripts + [language] {
            var st=stat()
            guard lstat(url.path,&st)==0,st.st_mode & S_IFMT==S_IFREG,st.st_mode & 0o022==0,
                  st.st_uid==geteuid() || st.st_uid==0 else {throw State.unavailable}
        }
        guard let node=runtime() else {throw State.runtime}
        return node
    }

    private func launch(_ directory:URL,scripts:[URL],arguments:[String],payload:Data?,entry:String="native.mjs") async throws -> Data {
        let node=try checkedRuntime(scripts)
        let process=Process(),pipe=Pipe()
        process.executableURL=node
        process.arguments=[directory.appendingPathComponent(entry).path]+arguments
        process.currentDirectoryURL=directory
        let input=Pipe()
        if let payload {
            // Keep project paths and confirmations out of process listings.
            try input.fileHandleForWriting.write(contentsOf:payload)
            try input.fileHandleForWriting.close()
            process.standardInput=input
        } else {process.standardInput=FileHandle.nullDevice}
        process.standardError=FileHandle.nullDevice
        process.standardOutput=pipe
        process.environment=["HOME":home.path,"PATH":"/usr/bin:/bin","LANG":"en_US.UTF-8","TOUKEN_LANGUAGE":AppLanguage.active.rawValue]
        if entry=="retention-native.mjs",let customDirectory,!customDirectory.isEmpty {
            process.environment?["CLAUDE_CONFIG_DIR"]=customDirectory
        }
        do {
            try Task.checkCancellation()
            try process.run()
            // The bridge only emits a fixed-size state, ticket or quota sample.
            // Let an already confirmed transaction finish even if the view closes.
            let deadline=ContinuousClock.now.advanced(by:.seconds(15))
            while process.isRunning {
                if ContinuousClock.now>=deadline {
                    process.terminate()
                    throw State.unavailable
                }
                try Task.checkCancellation()
                try await Task.sleep(for:.milliseconds(30))
            }
            guard process.terminationReason == .exit, process.terminationStatus==0,
                  let data=try pipe.fileHandleForReading.read(upToCount:4097),data.count<=4096 else {throw State.unavailable}
            return data
        } catch {
            if process.isRunning {process.terminate()}
            throw State.unavailable
        }
    }
}

extension ClaudeSetup {
    struct Protection:Decodable,Sendable {
        struct Plan:Decodable,Sendable {
            let action:ClaudeSetup.Plan.Action
            let confirm:String
            let existing:Bool,quota:Bool,combined:Bool,block:Bool
            let cap:Int
        }
        let state:State
        let plan:Plan?
        let block:Bool?,cap:Int?,barrier:Bool?
        init(_ state:State) {
            self.state=state
            plan=nil;block=nil;cap=nil;barrier=nil
        }

        // Blank means the separate context rule was not selected.
        static func limit(_ text:String)->Int? {
            if text.isEmpty {return 0}
            guard text.wholeMatch(of:#/[1-9][0-9]{0,8}/#) != nil else {return nil}
            return Int(text)
        }
    }

    enum Request:Sendable {
        case status, preview(block:Bool,cap:Int), previewUndo
        case commit(Protection.Plan,authorizeBlock:Bool)
        case allowOnce(String)
    }

    func protect(_ request:Request,enabled:Bool) async -> Protection {
        var arguments:[String],code:String?
        switch request {
        case .status:
            guard recorded(.protection) else {return Protection(.absent)}
            arguments=["status"]
        case let .preview(block,cap):
            guard enabled else {return Protection(.paused)}
            guard (0...999999999).contains(cap) else {return Protection(.invalid)}
            arguments=["preview",block ? "block":"warn",String(cap)]
        case .previewUndo:arguments=["preview-undo"]
        case let .commit(plan,authorized):
            guard plan.confirm.wholeMatch(of:#/[a-f0-9]{64}/#) != nil else {return Protection(.invalid)}
            if plan.action == .undo {
                arguments=["undo",plan.confirm]
            } else {
                guard enabled else {return Protection(.paused)}
                guard plan.block==authorized,(0...999999999).contains(plan.cap) else {return Protection(.invalid)}
                arguments=["apply",plan.block ? "block":"warn",String(plan.cap),plan.confirm]
                if authorized {arguments.append("--authorize-block")}
            }
        case let .allowOnce(value):
            guard value.wholeMatch(of:#/[a-f0-9]{24}/#) != nil else {return Protection(.invalidCode)}
            arguments=["allow-once"];code=value
        }
        do {
            let reply:Protection=try await invoke(.protection,arguments,code:code)
            if reply.state == .preview {
                guard let plan=reply.plan else {return Protection(.invalid)}
                switch request {
                case let .preview(block,cap) where plan.action == .apply && plan.block == block && plan.cap == cap:break
                case .previewUndo where plan.action == .undo:break
                default:return Protection(.invalid)
                }
            }
            return reply
        }
        catch let state as State {return Protection(state)}
        catch {return Protection(.unavailable)}
    }
}

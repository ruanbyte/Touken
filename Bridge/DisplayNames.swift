import Foundation
import CryptoKit
import Darwin

// Display-only metadata. Use the complete, scoped ledger alias, never the
// abbreviated tag in the UI or an excerpt of a user's first message.
enum PreviewSessionTitle {
    static func alias(_ id:String,provider:Provider)->String {
        var batch=ImportBatch(provider:provider)
        return Ledger.alias(Ledger.key(provider.rawValue,"—",batch.sessionAlias(id)),"S")
    }
    static func clean(_ raw:String?) -> String? {
        guard let raw,raw.utf8.count<=2048 else {return nil}
        let text=raw.split(whereSeparator:{ $0.isWhitespace }).joined(separator:" ")
        guard !text.isEmpty,!text.unicodeScalars.contains(where:{
            $0.properties.generalCategory == .control || $0.properties.isBidiControl
        }) else {return nil}
        return text.count>160 ? String(text.prefix(159))+"…":text
    }
}

// Adapted from CodeBurn src/codex-session-index.ts (MIT, © 2026 AgentSeal).
// Optional names never change usage or the completeness of a scan.
private struct CodexTitles {
    private var stamp:FolderFile.Stamp?
    var sessions=Set<String>() {didSet {if oldValue != sessions {stamp=nil;names.removeAll()}}}
    private var names=[String:String]()
    // Keep header metadata independent of the optional index and its file stamp.
    var workerNames=[String:String]()
    private mutating func read(home:URL,allowed:()->Bool) throws -> [String:String] {
        let root=home.appendingPathComponent(".codex")
        let path="session_index.jsonl"
        var info=stat()
        guard !sessions.isEmpty,allowed(),
              lstat(root.appendingPathComponent(path).path,&info)==0,
              info.st_mode & S_IFMT == S_IFREG,info.st_nlink==1,
              info.st_size>0,info.st_size<=8*1024*1024 else {
            stamp=nil; names.removeAll(); return [:]
        }
        let file=FolderFile(path:path,stamp:FolderFile.Stamp(info))
        let reader=try FolderReader(root)
        let values = try reader.withFile(file) { fd in
            if file.stamp==stamp {return names}
            var latest=[String:Date](),result=[String:String]()
            var count=0
            func accept(_ line:Data?) throws {
                try Task.checkCancellation()
                guard allowed() else {throw LocalError.notPermitted}
                count+=1
                guard count<=50_000 else {throw LocalError.tooLarge}
                guard let line,line.count<=16384,
                      let record=try? JSONSerialization.jsonObject(with:line) as? ImportObject,
                      let id=record["id"] as? String,!id.isEmpty,id.utf8.count<=256 else {return}
                let key=PreviewSessionTitle.alias(id,provider:.codex)
                guard sessions.contains(key),let raw=record["thread_name"] as? String else {return}
                // Order metadata independently of the local clock. Usage
                // timestamps have a future cutoff that doesn't apply here.
                let date=(record["updated_at"] as? String).flatMap { value -> Date? in
                    guard value.utf8.count<=35 else {return nil}
                    return try? Date(value,strategy:Date.ISO8601FormatStyle(includingFractionalSeconds:value.contains(".")))
                } ?? .distantPast
                guard date >= (latest[key] ?? .distantPast) else {return}
                latest[key]=date
                result[key]=PreviewSessionTitle.clean(raw)
            }
            let end=try reader.lines(fd,from:0,to:file.stamp.size) {try accept($0);return true}
            if end<file.stamp.size,file.stamp.size-end<=16384 {
                try accept(reader.read(fd,at:end,count:file.stamp.size-end))
            }
            return result
        }
        stamp=file.stamp
        return values
    }
    mutating func load(home:URL,allowed:()->Bool) throws -> [String:String] {
        do {
            let result=try read(home:home,allowed:allowed)
            names=result
            return allowed() ? workerNames.merging(result){_,title in title} : [:]
        } catch is CancellationError {throw CancellationError()}
        catch {stamp=nil;names.removeAll();return allowed() ? workerNames:[:]}
    }
}

// A counter delta may span multiple calls, models or context tiers. Keep the
// opaque ledger series private and expose only whether the rate applies.
extension Entry {
    public var isCumulativeMeasurement:Bool {series != nil}
    public var unclassifiedInput:Bool {pricing?.unclassifiedInput == true}
    public var pricingSpeed:String? {pricing?.speed == .disputed ? nil:pricing?.speed?.rawValue}
    public var hourWrite:Int? {
        guard case .hours(let count) = pricing?.duration else {return nil}
        return count
    }
}

// Adapted from CodeBurn src/providers/codex.ts and src/parser.ts (MIT, © 2026 AgentSeal).
// Only these measured dimensions enter the local vault. No raw settings, IDs or prices.
public struct PreviewPricing:Codable,Equatable,Sendable {
    enum Speed:String,Codable,Sendable {case standard,fast,flex,ultrafast,disputed}
    enum Duration:Codable,Equatable,Sendable {case hours(Int),disputed}
    var speed:Speed?
    var duration:Duration?
    // Only a missing bucket needs a flag. Older vaults encode no such key.
    var unclassifiedInput:Bool?

    static func codex(_ value:String?)->PreviewPricing? {
        switch value {
        case "priority","fast":return Self(speed:.fast)
        case "flex":return Self(speed:.flex)
        case "ultrafast":return Self(speed:.ultrafast)
        case "standard","default":return Self(speed:.standard)
        default:return nil
        }
    }
    static func claude(_ usage:ImportObject,written:Int?)->PreviewPricing? {
        var result=Self()
        switch usage.field("speed") {
        case "standard":result.speed = .standard
        case "fast":result.speed = .fast
        default:break
        }
        if let split=usage.object("cache_creation"),(try? split.checkMeasured()) != nil,
           let short=try? split.countValue("ephemeral_5m_input_tokens"),
           let long=try? split.countValue("ephemeral_1h_input_tokens"),short+long==written {
            result.duration = .hours(long)
        }
        return result == Self() ? nil:result
    }
    // Preserve independently known dimensions on a streaming completion.
    // Conflicting copies permanently revoke that particular dimension.
    static func merge(_ a:Self?,_ b:Self?)->Self? {
        guard var a else {return b}
        guard let b else {return a}
        if let speed=b.speed {a.speed = a.speed == nil || a.speed == speed ? speed:.disputed}
        if let duration=b.duration {a.duration = a.duration == nil || a.duration == duration ? duration:.disputed}
        return a
    }
    func valid(for row:Entry)->Bool {
        guard !row.isCumulativeMeasurement,self != Self() else {return false}
        switch row.provider {
        case .codex:return duration == nil && unclassifiedInput == nil
        case .claude:
            guard speed != .flex,speed != .ultrafast else {return false}
            if let unclassifiedInput {
                guard unclassifiedInput,row.valid,let read=row.cached,let write=row.written,let output=row.output,
                      row.total>read+write+output else {return false}
            }
            if case .hours(let count)=duration {
                guard let written=row.written,count>=0,count<=written else {return false}
            }
            return true
        default:return false
        }
    }
}

// One value per file cursor. It follows the scanner's transaction: an
// interrupted read cannot publish half a new role or revoke an old one.
// Store only opaque keys and measurement witnesses, never a thread name,
// path, parent identifier, arguments or message content.
struct CodexRoleFile {
    enum Origin:Equatable {
        case main, userRoot, worker(parent:String, envelope:String), unknown
    }
    struct Claim:Equatable {
        let at:Date, total:Int
        var valid:Bool
    }
    let session:String
    var identifiesSession=false
    var origin:Origin
    var verifiedParent=false
    var workerName:String?
    // Appending to a cursor keeps its identity. Reopening a replaced file
    // gets a fresh one, even when its header names the same session.
    fileprivate final class Marker {}
    fileprivate let source=Marker()
    fileprivate var revision=Marker()
    var claims=[String:Claim]() {didSet {revision=Marker()}}

    private static func valid(_ id:String)->Bool {
        id.utf8.count<=256 && !id.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
            !id.unicodeScalars.contains(where:{$0.properties.generalCategory == .control})
    }
    private static func logged(_ source:ImportObject)->Bool {
        (source["archiveTime"] as? Bool) != true && source.field("timestamp_source") != "archive_page"
    }
    static func validHeader(_ id:String,_ p:ImportObject,_ line:ImportObject)->Bool {
        Self.valid(id) && Self.logged(p) && Self.logged(line) &&
              (p["thread_id"]==nil || p["thread_id"] is NSNull || p.field("thread_id")?.utf8.elementsEqual(id.utf8)==true) &&
              ["id","thread_id","session_id"].allSatisfy({key in
                  guard let raw=line[key],!(raw is NSNull) else {return true}
                  guard let s=raw as? String,let expected=p.field(key) else {return false}
                  return s.utf8.elementsEqual(expected.utf8)
              })
    }
    init(_ header:CodexHeader,_ line:ImportObject) {
        let id=header.id
        session=PreviewSessionTitle.alias(id,provider:.codex)
        guard let p=line.object("payload"),header.hasExplicitID,Self.validHeader(id,p,line) else {origin = .unknown;return}
        // A matching thread ID does not require timing or agent evidence.
        identifiesSession = !header.titleSource && !header.reviewSource
        if header.acceptsOutputs {origin = .main;return}
        // Modern Codex explicitly marks user threads. This proves a family
        // root, not that the thread is eligible for turn/output analysis.
        if header.parent==nil, p.field("thread_source")=="user",
           ["cli","vscode"].contains(p.field("source") ?? ""),
           p["subagent_history_start_ordinal"]==nil || p["subagent_history_start_ordinal"] is NSNull {
            origin = .userRoot
            return
        }
        guard let parent=header.spawnParent,Self.valid(parent),parent != id,
              p.object("source")?.count==1,p.object("source")?.object("subagent")?.count==1,
              p["thread_source"]==nil || p["thread_source"] is NSNull || p.field("thread_source")=="subagent",
              header.envelope.map(Self.valid) != false else {
            origin = .unknown;return
        }
        origin = .worker(parent:PreviewSessionTitle.alias(parent,provider:.codex),
                         envelope:Ledger.key(parent,p.field("session_id") ?? ""))
        if let index=DisplayNames.active?.turnIndex,index.capturesTitles,index.allowed() {
            let spawn=p.object("source")?.object("subagent")?.object("thread_spawn")
            let candidates=[p["agent_nickname"],spawn?["agent_nickname"]].compactMap{$0}
            if let name=PreviewSessionTitle.clean(candidates.first as? String),
               candidates.allSatisfy({PreviewSessionTitle.clean($0 as? String)==name}) {
                workerName=name
            }
        }
    }
    mutating func observe(_ id:String,at:Date,total:Int,session:String,envelope:String?,verifiedRoot:String?,
                          response:String,consistent:Bool,line:ImportObject,p:ImportObject) {
        let key=Ledger.key(Provider.codex.rawValue,"—",id)
        guard claims.count<50_000 || claims[key] != nil else {return}
        let owner=p.field("thread_id")?.utf8.elementsEqual(session.utf8)==true
        let sid=p.field("session_id")
        let shared=envelope.map{sid?.utf8.elementsEqual($0.utf8)==true} ?? false
        var valid=consistent && Self.valid(response) && Self.logged(line) && Self.logged(p) &&
            p.object("usage").map(Self.logged)==true &&
            (p["session_id"]==nil || sid?.utf8.elementsEqual(session.utf8)==true || shared)
        let info=p.object("info")
        for raw in [p["info"],info?["last_token_usage"],info?["total_token_usage"]] {
            if let raw,!(raw is NSNull),!(raw is ImportObject) {valid=false}
        }
        for name in ["turn_id","root_turn_id"] {
            if let raw=p[name],!(raw is NSNull),(raw as? String).map(Self.valid) != true {valid=false}
        }
        switch origin {
        case .main:
            valid = valid && verifiedRoot==nil && (p["thread_id"]==nil || owner)
            if let turn=p.field("turn_id"),let root=p.field("root_turn_id"),!turn.utf8.elementsEqual(root.utf8) {valid=false}
        case .worker:
            // A nested worker can share a grandparent's session envelope.
            // Trust only the root resolved from the scanner's parent graph.
            if let root=verifiedRoot {
                valid = valid && owner && (envelope==nil || envelope?.utf8.elementsEqual(root.utf8)==true)
            } else {valid=false}
        case .unknown,.userRoot: valid=false
        }
        if let old=claims[key] {
            if !valid || old.total != total {claims[key]?.valid=false}
        } else {claims[key]=Claim(at:at,total:total,valid:valid)}
    }
}

// File-local witnesses follow the scanner's append/replace transaction.
// They are never serialized to history or reconstructed from old totals.
struct ClaudeContextEvidence {
    struct Message:Hashable {let id:String, session:String}
    struct Measurement:Hashable {let message:Message, at:Date, total:Int}
    var branches=Set<Message>(), unknownInputs=Set<Measurement>()
    var advisors=[Message:Message]()

    mutating func observe(_ row:Usage?,sidechain:Any?,usage:ImportObject,advisorOwner:String?=nil) {
        guard let row else {return}
        let marked=(sidechain as? NSNumber).map {CFGetTypeID($0)==CFBooleanGetTypeID() && $0.boolValue} ?? false
        // With all cache and output buckets known a positive remainder can
        // still be unclassified. Check the actual assistant/advisor record.
        var unknown=false
        if usage["input_tokens"]==nil || usage["input_tokens"] is NSNull,
           let read=row.cached, let written=row.written, let output=row.output,
           row.total>read+written+output {
            unknown=true
        }
        guard marked || unknown || advisorOwner != nil else {return}
        let id=Ledger.key(Provider.claude.rawValue,"—",row.id)
        let session=Ledger.alias(Ledger.key(Provider.claude.rawValue,"—",row.session),"S")
        let message=Message(id:id,session:session)
        if marked {branches.insert(message)}
        if unknown {unknownInputs.insert(Measurement(message:message,at:row.date,total:row.total))}
        if let advisorOwner {
            let owner=Ledger.key(Provider.claude.rawValue,"—",advisorOwner)
            advisors[message]=Message(id:owner,session:session)
        }
    }
}

// Only used by Preview. The collector runs synchronously with a single scanner.
// Retain neither a working directory nor a session identifier for display.
public enum PreviewRoute:String,Sendable {
    case bedrock,openrouter,vertex,conflict

    // CodeBurn 0.9.29 src/models.ts, narrowed to known model families.
    // Raw endpoint and model strings never leave the reader.
    static func endpoint(_ field:Any?)->String? {
        guard let field,!(field is NSNull) else {return nil}
        return field as? String ?? ""
    }
    static func providerField(_ name:String?)->Self? {
        guard let name,name.utf8.count<=64 else {return nil}
        switch name {
        case "amazon-bedrock":return .bedrock
        case "openrouter":return .openrouter
        case "google-vertex","google-vertex-anthropic":return .vertex
        default:return name.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()=="bedrock" ? .bedrock:nil
        }
    }
    static func infer(_ model:String?)->Self? {
        guard let model,model.utf8.count<=128,model.contains("."),
              model.utf8.allSatisfy({$0<128}),model.contains("-") else {return nil}
        let id=model.lowercased()
        guard id.contains("anthropic.claude-") || id.contains("openai.gpt-") else {return nil}
        return id.range(of:#"\A(?:(?:us|eu|apac|global|jp|au|us-gov)\.)?(?:anthropic\.claude|openai\.gpt)-[a-z0-9][a-z0-9.-]*(?:-v[0-9]+:[0-9]+)?\z"#,options:.regularExpression)==nil ? nil:.bedrock
    }
}

public final class DisplayNames {
    @TaskLocal static var active: DisplayNames?
    public init() {}
    private(set) var turnIndex:TurnIndex?
    private var codexTitles=CodexTitles()
    public func setTurnCapture(_ enabled:Bool,titles:Bool=false,whileAllowed:@escaping ()->Bool = {true}) {
        codexTitles=CodexTitles()
        roleSources.removeAll()
        turnIndex=enabled ? TurnIndex(allowed:whileAllowed):nil
        turnIndex?.capturesTitles=titles
    }
    public func sessionTitles(_ provider:Provider,home:URL) throws -> [String:String] {
        guard let index=turnIndex,index.capturesTitles,index.allowed() else {return [:]}
        switch provider {
        case .codex:return try codexTitles.load(home:home,allowed:index.allowed)
        case .claude:return index.sessionTitles
        default:return [:]
        }
    }
    public func turnEvidence(_ entry:Entry)->TurnEvidence? {
        turnIndex?.evidence(entry)
    }
    // Ephemeral evidence, keyed by the same opaque identifier as a local
    // ledger row. Reopening a historical ledger alone cannot prove calls.
    private struct Call {
        let at:Date, total:Int, primary:Bool
    }
    private var calls = [String:Call]()
    private var changedCalls=Set<String>()
    private struct RouteClaim:Equatable {
        let at:Date,total:Int
        var route:PreviewRoute?
        let completed:Bool
    }
    private var routes=[String:RouteClaim]()
    func observeRoute(_ row:Usage,provider:Provider,model:String?,endpoints:(String?,String?),completed:Bool) {
        guard row.cumulative==nil,provider != .grokBuild else {return}
        let a=PreviewRoute.providerField(endpoints.0),b=PreviewRoute.providerField(endpoints.1)
        var route=a ?? b ?? PreviewRoute.infer(model)
        // Migration copies may repeat one measured message with a
        // provider field missing. Never prefer the more specific copy.
        guard route != nil || provider == .opencode || provider == .kilo || provider == .claude else {return}
        if endpoints.0 != nil,endpoints.1 != nil,a != b {route = .conflict}
        let id=Ledger.key(provider.rawValue,"—",row.id)
        guard routes.count<250_000 || routes[id] != nil else {return}
        var claim=RouteClaim(at:row.date,total:row.total,route:route,completed:completed)
        if let old=routes[id] {
            if old==claim || old.route == .conflict || old.route==nil && route==nil {return}
            // ImportConversations confirms a Claude prefix against the
            // same message, model, date and individual token buckets.
            if provider == .claude,old.route==route,old.at==row.date,
               completed,let output=row.output,output>0,old.total==row.total-output {
                routes[id]=claim
                changedCalls.insert(id)
                return
            }
            if provider == .claude,old.route==route,old.at==row.date,old.completed,
               row.output==0,old.total>row.total {return}
            claim.route = .conflict
        }
        routes[id]=claim
        if claim.route != nil {changedCalls.insert(id)}
    }
    public func billingRoute(_ entry:Entry)->PreviewRoute? {
        guard entry.scope=="—",!entry.isCumulativeMeasurement,!entry.isClineSummary,
              let claim=routes[entry.id],claim.route != nil else {return nil}
        return claim.at==entry.date && claim.total==entry.total ? claim.route:.conflict
    }
    private var claudeBranches=Set<ClaudeContextEvidence.Message>()
    private var unverifiedInputs=Set<ClaudeContextEvidence.Measurement>()
    func updateClaudeEvidence(_ files:[ClaudeContextEvidence]) {
        var branches=Set<ClaudeContextEvidence.Message>(), unknown=Set<ClaudeContextEvidence.Measurement>()
        for file in files {
            branches.formUnion(file.branches)
            unknown.formUnion(file.unknownInputs)
        }
        // The prefix may be the only marked copy. Its completion can change
        // the total and supply additional advisors, even in another file.
        for file in files {
            for (child,owner) in file.advisors where branches.contains(owner) {branches.insert(child)}
        }
        for key in branches.symmetricDifference(claudeBranches) {changedCalls.insert(key.id)}
        for key in unknown.symmetricDifference(unverifiedInputs) {changedCalls.insert(key.message.id)}
        claudeBranches=branches
        unverifiedInputs=unknown
    }
    public func clearClaudeEvidence() {updateClaudeEvidence([])}
    public func claudeEvidence(_ entry:Entry)->(sidechain:Bool,inputUnverified:Bool) {
        guard entry.provider == .claude, entry.scope=="—" else {return (false,false)}
        let message=ClaudeContextEvidence.Message(id:entry.id,session:entry.session)
        return (claudeBranches.contains(message),
                unverifiedInputs.contains(.init(message:message,at:entry.date,total:entry.total)))
    }
    private struct Role:Equatable {
        let owner:String,worker:Bool,at:Date,total:Int
        let root:String?
    }
    private var roles=[String:Role]()
    private var roleSources=[ObjectIdentifier:CodexRoleFile]()
    public func clearRoles() {
        codexTitles=CodexTitles()
        roleSources.removeAll()
        changedCalls.formUnion(roles.keys)
        roles.removeAll()
    }
    // The prior value shares the scanner's copy-on-write dictionaries.
    // Only inspect changed files. A deletion, a changed ancestor, a disputed
    // old claim or a large batch must use the complete resolver below.
    private func appendedRoleKeys(_ files:[CodexRoleFile])->Set<String>? {
        guard !files.isEmpty,files.count == roleSources.count,changedCalls.count<=16 else {return nil}
        // A previously unmeasured claim may now have a matching call.
        var keys=changedCalls
        for file in files {
            guard let prior=roleSources[ObjectIdentifier(file.source)],prior.origin==file.origin else {return nil}
            if prior.revision === file.revision {continue}
            var matched=0
            for (key,claim) in file.claims {
                if let old=prior.claims[key] {
                    guard old==claim else {return nil}
                    matched+=1
                } else {
                    keys.insert(key)
                    guard keys.count<=16 else {return nil}
                }
            }
            guard matched==prior.claims.count else {return nil}
        }
        return keys
    }
    func updateRoles(_ files:[CodexRoleFile]) {
        var origins=[String:CodexRoleFile.Origin]()
        var sources=[ObjectIdentifier:CodexRoleFile]()
        for file in files {
            sources[ObjectIdentifier(file.source)]=file
            if let prior=origins[file.session],prior != file.origin {origins[file.session] = .unknown}
            else {origins[file.session]=file.origin}
        }
        let keys=sources.count==files.count ? appendedRoleKeys(files):nil
        roleSources=sources.count==files.count ? sources:[:]
        if turnIndex?.capturesTitles==true {
            let invalid=Set(files.compactMap{$0.identifiesSession ? nil:$0.session})
            codexTitles.sessions=Set(origins.keys).subtracting(invalid)
            var workers=[String:String](),conflicts=Set<String>()
            for file in files where codexTitles.sessions.contains(file.session) {
                guard case .worker?=origins[file.session],let name=file.workerName else {continue}
                if let prior=workers[file.session],prior != name {conflicts.insert(file.session)}
                workers[file.session]=name
            }
            for key in conflicts {workers[key]=nil}
            codexTitles.workerNames=workers
        }
        var result=[String:Role](),disputed=Set<String>()
        // The scanner already validates each spawn against its verifiedRoot
        // and revokes it on ancestor loss. Resolve only those links, rejecting
        // ambiguous copies anywhere on the path. Match the scanner depth cap.
        func rootAlias(_ origin:CodexRoleFile.Origin)->String? {
            var node=origin
            for _ in 0..<32 {
                guard case let .worker(parent,_)=node,let ancestor=origins[parent] else {return nil}
                if ancestor == .main || ancestor == .userRoot {return parent}
                node=ancestor
            }
            return nil
        }
        for file in files {
            guard let origin=origins[file.session],origin != .unknown,origin != .userRoot else {continue}
            let root=rootAlias(origin)
            func include(_ key:String,_ claim:CodexRoleFile.Claim) {
                guard calls[key] != nil else {return}
                let role=Role(owner:file.session,worker:origin != .main,at:claim.at,total:claim.total,root:root)
                if !claim.valid || (result[key] != nil && result[key] != role) {
                    disputed.insert(key)
                } else {result[key]=role}
            }
            if let keys {
                // Check every copy for the affected IDs, including witnesses
                // in files that did not change during this scan.
                for key in keys {
                    if let claim=file.claims[key] {include(key,claim)}
                }
            } else {
                for (key,claim) in file.claims {include(key,claim)}
            }
        }
        for key in disputed {result[key]=nil}
        if let keys {
            for key in keys where roles[key] != result[key] {
                roles[key]=result[key]
                changedCalls.insert(key)
            }
            return
        }
        for (key,old) in roles where result[key] != old {changedCalls.insert(key)}
        for key in result.keys where roles[key]==nil {changedCalls.insert(key)}
        roles=result
    }
    public func isSubagent(_ entry:Entry)->Bool? {
        agentRole(entry)?.worker
    }
    public func agentRole(_ entry:Entry)->(worker:Bool,root:String?)? {
        guard entry.provider == .codex,primaryCall(entry)==true,let role=roles[entry.id],
              role.at==entry.date,role.total==entry.total,role.owner==entry.session else {return nil}
        return (role.worker,role.root)
    }
    public func callsChanged(in existing:Ledger)->Bool {
        changedCalls.contains {existing.facts[$0] != nil} ||
            turnIndex?.changed.contains {existing.facts[$0] != nil} == true
    }
    public func finishCalls() {
        changedCalls.removeAll()
        turnIndex?.changed.removeAll()
    }
    func observeCall(_ row:Usage,provider:Provider,key:[String],response:Bool) {
        guard row.cumulative == nil else {return}
        let primary:Bool
        switch provider {
        case .codex where response && key.first == "response":primary=true
        case .claude where key.count==1 && (row.output ?? 0)>0:primary=true
        case .claude where key.count==3 && key.first=="advisor":primary=false
        default:return
        }
        let id=Ledger.key(provider.rawValue,"—",row.id)
        guard calls.count<250_000 || calls[id] != nil else {return}
        // A duplicate may arrive with a different logging timestamp. The
        // ledger keeps the first measurement, even across a replay.
        if let old=calls[id],old.total==row.total,old.primary==primary {return}
        calls[id]=Call(at:row.date,total:row.total,primary:primary)
        changedCalls.insert(id)
    }
    public func primaryCall(_ entry:Entry)->Bool? {
        guard entry.scope=="—",!entry.isCumulativeMeasurement,let call=calls[entry.id],
              entry.date==call.at,entry.total==call.total else {return nil}
        return call.primary
    }
    private var labels = [String:(String,String)]()
    public private(set) var revision = 0
    private var ambiguous = Set<String>()
    public func collecting<T>(_ body:() throws -> T) rethrows -> T {
        try Self.$active.withValue(self, operation:body)
    }
    func note(_ path:String?, _ alias:String) {
        guard let path, path.first == "/", path.utf8.count <= 4096 else {return}
        let id = Ledger.alias(alias,"P")
        guard id != "—", !ambiguous.contains(id) else {return}
        let key = Data(SHA256.hash(data:Data(path.utf8))).base64EncodedString()
        if let prior = labels[id] {
            if prior.0 != key { ambiguous.insert(id); labels[id] = nil; revision += 1 }
            return
        }
        let name = path == NSHomeDirectory() ? "个人目录" : String((path as NSString).lastPathComponent
            .filter { !$0.isNewline && !$0.unicodeScalars.contains { $0.properties.isBidiControl || $0.properties.generalCategory == .control } }.prefix(96))
        if !name.isEmpty { labels[id] = (key,name); revision += 1 }
    }
    // Persist only labels belonging to accepted entries. The hashed path key
    // distinguishes equal folder names without storing full paths.
    public struct Label:Codable,Equatable {
        let key:String
        let name:String
    }
    public func export(for ledger:Ledger) -> [String:Label] {
        var result = [String:Label]()
        for id in ledger.rawProjects {
            if let pair = labels[id] { result[id] = Label(key:pair.0,name:pair.1) }
        }
        return result
    }
    public func restore(_ saved:[String:Label], for ledger:Ledger) {
        for id in ledger.rawProjects {
            guard let label = saved[id], Data(base64Encoded:label.key)?.count == 32,
                  !label.name.isEmpty, label.name.count <= 96, !label.name.contains("/"),
                  !label.name.unicodeScalars.contains(where:{ $0.properties.isBidiControl || $0.properties.generalCategory == .control })
            else { continue }
            labels[id] = (label.key,label.name)
        }
    }
    public func label(_ id:String) -> (String,String)? { labels[id] }
}

public extension Ledger {
    var previewRows:Dictionary<String,Entry>.Values { facts.values }

    // Persist only missing input classification, never branch or turn data.
    // Match a complete measurement, so a partial replay cannot clear a flag.
    mutating func reconcileClaudeInputs(_ report:ParseReport,names:DisplayNames)->Bool {
        var changed=false
        for usage in report.rows {
            let id=Self.key(Provider.claude.rawValue,"—",usage.id)
            guard var row=facts[id],row.provider == .claude,row.date==usage.date,row.total==usage.total,
                  row.cached != nil,row.written != nil,row.output != nil,
                  row.cached==usage.cached,row.written==usage.written,row.output==usage.output else {continue}
            let missing=names.claudeEvidence(row).inputUnverified
            guard missing != row.unclassifiedInput else {continue}
            var value=row.pricing ?? PreviewPricing()
            value.unclassifiedInput=missing ? true:nil
            row.pricing=value == PreviewPricing() ? nil:value
            facts[id]=row
            changed=true
        }
        return changed
    }

    // The generic ledger archive intentionally excludes Mac-only fields.
    // Keep this typed supplement separate so earlier backups still import.
    var previewPricing:[String:PreviewPricing] {facts.compactMapValues(\.pricing)}
    func acceptsPricing(_ values:[String:PreviewPricing])->Bool {
        values.count<=facts.count && values.allSatisfy { id,value in
            guard let row=facts[id] else {return false}
            return value.valid(for:row)
        }
    }
    mutating func restorePricing(_ values:[String:PreviewPricing],preserving local:Ledger)throws {
        // Apply only to new rows the normal restore admitted. No local row
        // may be changed by an older backup with different tier evidence.
        for (id,value) in values where local.facts[id]==nil {
            guard var row=facts[id] else {continue}
            guard value.valid(for:row) else {throw LocalError.invalid}
            row.pricing=value
            facts[id]=row
        }
    }
}

public extension Ledger {
    // Only the committed ledger can substantiate an append. Check candidate
    // keys against both sides, including duplicates and rejected input.
    func previewInsertions(_ report:ParseReport,provider:Provider,since old:Ledger,
                           expected:Int) -> [Entry]? {
        guard count == old.count + expected, expected <= 8192 else {return nil}
        if expected == 0 {return []}
        var result = [String:Entry]()
        for usage in report.rows {
            let key = Self.key(provider.rawValue,"—",usage.id)
            if old.facts[key] == nil, let fact = facts[key] {result[key] = fact}
        }
        return result.count == expected ? Array(result.values) : nil
    }
}

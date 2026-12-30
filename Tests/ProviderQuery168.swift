import Foundation

// Synthetic credentials and a closed HTTP transcript only. An unexpected
// request (including a retry or a provider mix-up) fails before any I/O.
@main struct ProviderQuery168 {
    typealias Query = ProviderQuery
    typealias Issue = Query.Issue
    static let now = Date(timeIntervalSince1970: 1_795_264_200)
    static let date = "Sat, 21 Nov 2026 12:30:00 GMT"
    static let key = "oc_sk_SYNTHETIC_ONLY"
    static let me = "https://opencode.ai/console/api/v2/me"
    static let usage = "https://opencode.ai/inference/go/v1/usage"
    static let profile = "https://ai-gateway.kilo.ai/api/v1/profile"
    static let member = """
        {"workspace":{"id":"org_test","name":"PRIVATE"},"credential":{"kind":"personal_key",
        "user":{"id":"user_test","email":"PRIVATE"},"key_id":"sk_test","expires_at":null}}
        """
    static let service = """
        {"workspace":{"id":"org_test"},"credential":{"kind":"service_key",
        "service_account":{"id":"svcacct_test"},"key_id":"key_test","expires_at":"2026-11-21T12:31:00Z"}}
        """
    static let meters = """
        {"usage":{
        "rolling":{"status":"ok","percent":30,"resetsAt":"2026-11-21T15:00:00.000Z"},
        "weekly":{"status":"rate-limited","percent":100,"resetsAt":"2026-11-23T00:00:00Z"},
        "monthly":{"status":"ok","percent":0,"resetsAt":"2026-12-01T08:00:00+08:00"}}}
        """
    static let personal = """
        {"account":{"id":"acct_123","name":"PRIVATE"},"organization":null,
        "balance":{"credits":14.25,"isDepleted":false}}
        """
    static let team = personal.replacingOccurrences(of: "null", with: #"{"id":"org_123"}"#)
    static func kilo(_ changes: [String: Any] = [:]) -> String {
        let base: [String: Any] = ["iss":"https://uts.kiloapps.io", "scope":"kilo-gateway:profile.read", "exp":1_795_264_800]
        let payload = try! JSONSerialization.data(withJSONObject:base.merging(changes){ _,new in new })
        return "fake." + payload.base64EncodedString().replacingOccurrences(of:"+",with:"-")
            .replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"") + ".SYNTHETIC_ONLY"
    }

    struct Reply: Sendable {
        let data: Data
        let status: Int
        let headers: [String:String]
        let redirect: Bool
        init(_ body: String, _ status: Int = 200, headers: [String:String] = [:], redirect: Bool = false) {
            data = Data(body.utf8)
            self.status = status
            self.headers = ["Date":date, "Content-Type":"application/json; charset=utf-8"]
                .merging(headers) { _, new in new }
            self.redirect = redirect
        }
    }
    actor Transcript {
        var bindings = [Query.Binding]()
        let token: String
        var pending: [Reply]
        var count = 0
        init(_ token: String, _ replies: [Reply]) {
            self.token = token
            pending = replies
        }
        func record(_ b: Query.Binding) { bindings.append(b) }
        func send(_ request: URLRequest) throws -> (Data,HTTPURLResponse) {
            let paths = token == key ? [me,usage,me] : [profile]
            precondition(!pending.isEmpty && request.url?.absoluteString == paths[count])
            precondition(request.httpMethod == "GET" && request.httpBody == nil)
            precondition(request.value(forHTTPHeaderField:"Authorization") == "Bearer " + token)
            precondition(request.value(forHTTPHeaderField:"Accept") == "application/json")
            precondition(request.value(forHTTPHeaderField:"Cookie") == nil && !request.httpShouldHandleCookies)
            precondition(request.value(forHTTPHeaderField:"X-KiloCode-OrganizationId") == nil)
            precondition(request.cachePolicy == .reloadIgnoringLocalCacheData)
            precondition(request.value(forHTTPHeaderField:"Cache-Control")?.contains("no-store") == true)
            count += 1
            let reply = pending.removeFirst()
            let url = reply.redirect ? URL(string:"https://invalid.example/")! : request.url!
            return (reply.data,HTTPURLResponse(url:url,statusCode:reply.status,httpVersion:nil,headerFields:reply.headers)!)
        }
    }

    static func run(_ provider: Query.Provider, _ token: String, _ replies: [Reply],
                    expected: Query.Binding? = nil, transcript: Transcript? = nil) async throws -> Query.Report {
        let t = transcript ?? Transcript(token,replies)
        let q = Query(now:{now},send:{try await t.send($0)})
        return try await q.query(provider,token:token,expected:expected,onBind:{await t.record($0)})
    }
    static func reject(_ issue: Issue, _ provider: Query.Provider, _ token: String,
                       _ replies: [Reply] = [], expected: Query.Binding? = nil,
                       line: UInt = #line) async {
        let t = Transcript(token,replies)
        do {
            _ = try await run(provider,token,replies,expected:expected,transcript:t)
            fatalError("Invalid observation accepted",line:line)
        } catch {
            precondition(error as? Issue == issue,"Expected \(issue), got \(error)",line:line)
        }
        let count = await t.count
        precondition(count == replies.count,"Unexpected number of requests",line:line)
    }

    static func go() async throws {
        let report = try await run(.go,key,[Reply(member),Reply(meters),Reply(member)])
        let binding = report.binding
        // Reference digests computed independently with Portable's Node contract.
        precondition(binding.kind == "workspace-member" && binding.scope == "1df0095f8ae7c28fdc0c40fa")
        precondition(binding.key == "12b2820cf1639904311da5771de1e5bb65c77073fdc7c555df395942df42896b")
        precondition(binding.expires == nil && report.observed == now && report.expires == now + 300)
        precondition(report.windows.map(\.used) == [30,100,0] && report.windows.map(\.remaining) == [70,0,100])
        precondition(report.windows.map(\.limited) == [false,true,false] && report.balance == nil)
        precondition(report.windows.map(\.period) == ["rolling","weekly","monthly"])
        precondition(report.windows[2].reset == now + 9 * 86400 + 41400)
        precondition(!["PRIVATE","SYNTHETIC_ONLY","user_test","org_test","sk_test"].contains {String(describing:report).contains($0)})
        let early = meters.replacingOccurrences(of:"15:00:00.000",with:"12:30:15.125")
        let team = try await run(.go,key,[Reply(service),Reply(early),Reply(service)])
        precondition(team.binding.kind == "workspace-service" && team.binding.scope == "4bee89915360fd822371ec2f")
        precondition(team.expires == now + 60 && team.windows.map(\.expires) == [now + 15.125,now + 60,now + 60])
        let short = member.replacingOccurrences(of:"null",with:#""2026-11-21T12:31:00Z""#)
        let tightened = try await run(.go,key,[Reply(short),Reply(meters),Reply(member)],expected:binding)
        let later = try await run(.go,key,[Reply(member),Reply(meters),Reply(member)],expected:tightened.binding)
        precondition(later.binding.expires == now + 60 && later.windows.allSatisfy {$0.expires == now + 60})
        let second = try await run(.go,key,[Reply(member),Reply(meters),Reply(short)])
        precondition(second.binding == later.binding)
        let failed = Transcript(key,[Reply(short),Reply("PRIVATE",503)])
        do {
            _ = try await run(.go,key,[],expected:binding,transcript:failed)
            fatalError("Failed refresh accepted")
        } catch { precondition(error as? Issue == .unavailable) }
        let seen = await failed.bindings
        precondition(seen == [later.binding])
        // Revocation while the first identity is being pinned must prevent
        // the usage request, even if a transport ignores task cancellation.
        let revoked = Transcript(key,[Reply(member)])
        let reader = Query(now:{now},send:{try await revoked.send($0)})
        do {
            _ = try await reader.query(.go,token:key,onBind:{ _ in
                withUnsafeCurrentTask { $0?.cancel() }
            })
            fatalError("Grant revoked before the meter request")
        } catch { precondition(error as? Issue == .cancelled) }
        let sent = await revoked.count
        precondition(sent == 1)
        let expired = Query.Binding(kind:binding.kind,scope:binding.scope,key:binding.key,expires:now)
        await reject(.expired,.go,key,expected:expired)
        for (old,new) in [("org_test","wrk_other"),("user_test","acc_other"),("sk_test","key_other")] {
            let change = Reply(member.replacingOccurrences(of:old,with:new))
            await reject(.changed,.go,key,[change],expected:binding)
            await reject(.changed,.go,key,[Reply(member),Reply(meters),change])
        }
        await reject(.expired,.go,key,[Reply(short.replacingOccurrences(of:"12:31",with:"12:30"))])
        for invalid in ["",kilo(),"sk_fixture","oc_sk_value\n","oc_sk_" + String(repeating:"a",count:16384)] {
            await reject(.credential,.go,invalid)
        }
        for (old,new) in [("personal_key","session"),("org_test","other"),("user_test","svcacct_test"),("expires_at","unknown")] {
            await reject(.malformed,.go,key,[Reply(member.replacingOccurrences(of:old,with:new))])
        }
        for bad in [#"{"error":"PRIVATE"}"#,#"{"usage":{"estimated":true}}"#] {
            await reject(.malformed,.go,key,[Reply(member),Reply(bad)])
        }
        for patch in [#""percent":"30""#,#""percent":false"#,#""percent":45.5"#,#""percent":-1"#,
                      #""percent":101"#,#""percent":null"#,#""other":0"#,#""percent":30,"estimated":true"#,
                      #""percent":30,"source":"Projected""#,#""percent":30,"verified":false"#,
                      #""percent":30,"official":1"#,#""percent":30,"stale":0"#] {
            let bad = meters.replacingOccurrences(of:#""percent":30"#,with:patch)
            await reject(.malformed,.go,key,[Reply(member),Reply(bad),Reply(member)])
        }
        for (old,new,issue) in [("ok","rate-limited",Issue.malformed),("ok","unknown",.malformed),
                               ("11-21","11-31",.malformed),(".000Z","",.malformed),("15:00","24:00",.malformed),
                               ("15:00","12:30",.stale),("15:00","17:31",.stale)] {
            let bad = meters.replacingOccurrences(of:old,with:new)
            await reject(issue,.go,key,[Reply(member),Reply(bad),Reply(member)])
        }
        print("PASS Go identity, keys, windows, per-window expiry, grant tightening, invalid input")
    }

    static func balances() async throws {
        let token = kilo(["org":"org_123"])
        let org = try await run(.kilo,token,[Reply(team)])
        precondition(org.binding.kind == "organization" && org.binding.scope == "8dcbf8a750afd8e1b04bfb1d")
        precondition(org.binding.key == nil && org.binding.expires == now + 600 && org.expires == now + 300)
        precondition(org.windows.isEmpty && org.balance == Query.Balance(credits:14.25,isDepleted:false))
        precondition(!["PRIVATE","SYNTHETIC_ONLY","org_123","acct_123"].contains {String(describing:org).contains($0)})
        let temp = kilo(["exp":1_795_264_225])
        for amount in [0.0,-0.125,12.47] {
            let body = personal.replacingOccurrences(of:"14.25",with:String(amount))
                .replacingOccurrences(of:"false",with:String(amount <= 0))
            let observation = try await run(.kilo,temp,[Reply(body)])
            precondition(observation.windows.isEmpty && observation.balance?.credits == amount)
            precondition(observation.binding.kind == "personal" && observation.binding.scope == "b68a8bfcd43ab16e723821b9")
            let next = try await run(.kilo,kilo(),[Reply(body)],expected:observation.binding)
            precondition(next.expires == now + 25 && next.binding.expires == now + 25)
        }
        await reject(.changed,.kilo,kilo(),[Reply(team)])
        await reject(.changed,.kilo,token,[Reply(personal)])
        await reject(.changed,.kilo,token,[Reply(team.replacingOccurrences(of:"acct_123",with:"acct_other"))],expected:org.binding)
        await reject(.changed,.kilo,kilo(),[Reply(personal)],expected:org.binding)
        await reject(.expired,.kilo,kilo(["exp":1_795_264_200]))
        for invalid in [key,"kilo_pat_test","kilo_bot_test","fake.fake.fake",kilo(["iss":"example"]),
                        kilo(["scope":"kilo-gateway:inference"]),kilo(["org":false]),kilo(["sub":"bot-sa-fixture"]),
                        kilo(["exp":true]),kilo(["exp":"1795264800"])] {
            await reject(.credential,.kilo,invalid)
        }
        for (old,new) in [("14.25",#""1""#),("14.25","true"),("14.25","0"),("14.25","null"),("credits","usd"),
                          ("false","0"),("acct_123",""),("organization","other"),("balance","estimatedBalance"),
                          (#""credits""#,#""estimated":true,"credits""#),(#""account""#,#""source":"Cached","account""#)] {
            await reject(.malformed,.kilo,kilo(),[Reply(personal.replacingOccurrences(of:old,with:new))])
        }
        print("PASS Kilo personal/organization, original credits, zero/negative/missing and wrong grants")
    }

    static func transport() async throws {
        for (status,expected) in [(302,Issue.unavailable),(401,.expired),(403,.denied),(429,.limited),(503,.unavailable)] {
            await reject(expected,.kilo,kilo(),[Reply("PRIVATE",status,headers:["Location":"https://invalid.example/"])])
        }
        await reject(.unavailable,.kilo,kilo(),[Reply(personal,redirect:true)])
        for headers in [["Age":"1"],["Date":"Sat, 21 Nov 2026 12:25:00 GMT"],["Date":"Sat, 21 Nov 2026 12:30:01 GMT"],
                        ["Date":""],["Date":"Fri, 21 Nov 2026 12:30:00 GMT"]] {
            await reject(.stale,.kilo,kilo(),[Reply(personal,headers:headers)])
        }
        for headers in [["Content-Type":"text/plain"],["Content-Length":"65537"],["Content-Length":"invalid"]] {
            await reject(.malformed,.kilo,kilo(),[Reply(personal,headers:headers)])
        }
        await reject(.malformed,.kilo,kilo(),[Reply(personal + String(repeating:" ",count:65536))])
        await reject(.malformed,.kilo,kilo(),[Reply("PRIVATE")])
        let oldest = Reply(member,headers:["Date":"Sat, 21 Nov 2026 12:25:01 GMT"])
        let go = try await run(.go,key,[oldest,Reply(meters),Reply(member)])
        precondition(go.expires == now + 1)
        for (code,issue) in [(URLError.Code.notConnectedToInternet,Issue.unavailable),(.timedOut,.timeout)] {
            let q = Query(now:{now},send:{_ in throw URLError(code)})
            do { _ = try await q.query(.go,token:key); fatalError("Network failure accepted") }
            catch { precondition(error as? Issue == issue) }
        }
        let slow = Query(now:{now},timeout:.milliseconds(30),send:{_ in
            try await Task.sleep(for:.seconds(20))
            fatalError("Request was not cancelled")
        })
        do { _ = try await slow.query(.go,token:key); fatalError("Late read accepted") }
        catch { precondition(error as? Issue == .timeout) }
        let revoke = Task { try await slow.query(.kilo,token:kilo()) }
        revoke.cancel()
        do { _ = try await revoke.value; fatalError("Cancelled read accepted") }
        catch { precondition(error as? Issue == .cancelled) }
        print("PASS HTTP guards, redirect, age, size limits, timeout, cancellation")
    }

    static func main() async throws {
        try await go()
        try await balances()
        try await transport()
    }
}

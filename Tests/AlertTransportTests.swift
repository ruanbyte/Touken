import Foundation

@main enum AlertTransportTests {
    private static let bark = "fixtureBarkDevice"
    private static let wechat = "SCT123456789abc"
    private static let bot = "123456:fixtureTokenTest123456789abcdef"

    private final class Link: @unchecked Sendable {
        private let lock = NSLock()
        private var nonce = ""
        func record(_ url: URL) {
            lock.withLock {
                precondition(url.host == "t.me" && url.path == "/TestToukenBot" && !url.absoluteString.contains(bot))
                nonce = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first?.value ?? ""
                precondition(nonce.count == 36)
            }
        }
        var value: String { lock.withLock { nonce } }
    }

    private static func reply(_ request: URLRequest, _ text: String, status: Int = 200, other: Bool = false) -> (Data,HTTPURLResponse) {
        precondition(request.httpMethod == "POST" && request.url?.scheme == "https" && request.url?.query == nil)
        let url = other ? URL(string:"https://wrong.invalid")! : request.url!
        return (Data(text.utf8), HTTPURLResponse(url:url,statusCode:status,httpVersion:nil,headerFields:nil)!)
    }

    private static func rejects(_ transport: AlertTransport, _ channel: PhoneChannel, _ value: String,
                                issue: AlertTransport.Issue = .input) async {
        do {
            _ = try await transport.prepare(channel,input:value) { _ in preconditionFailure() }
            preconditionFailure()
        } catch {
            precondition((error as? AlertTransport.Issue) == issue && !error.localizedDescription.contains(value))
        }
    }

    static func main() async throws {
        let link = Link()
        let transport = AlertTransport(request: { request in
            let url = request.url!, body = request.httpBody!
            switch url.host {
            case "api.day.app":
                precondition(url.path == "/push" && !url.absoluteString.contains(bark))
                let fields = try JSONDecoder().decode([String:String].self,from:body)
                precondition(fields == ["device_key":bark,"title":"Touken","body":"5%","isArchive":"0"])
                return reply(request,#"{"code":200}"#)
            case "sctapi.ftqq.com":
                precondition(url.path == "/"+wechat+".send")
                precondition(String(decoding:body,as:UTF8.self) == "channel=9&title=Touken%20123456&desp=5%25%20%26channel%3D8%2B")
                return reply(request,#"{"code":0,"data":{"errno":0,"pushid":"12345"}}"#)
            case "api.telegram.org":
                precondition(url.path.hasPrefix("/bot"+bot+"/"))
                switch url.lastPathComponent {
                case "getMe": return botIdentity(request)
                case "getWebhookInfo": return reply(request,#"{"ok":true,"result":{"url":""}}"#)
                case "getUpdates":
                    let fields = try JSONDecoder().decode([String:Int].self,from:body)
                    precondition(fields == ["limit":100,"timeout":5])
                    let now = Int(Date().timeIntervalSince1970)
                    func update(_ id: Int, group: Bool = false, isBot: Bool = false, wrong: Bool = false, old: Bool = false) -> [String:Any] {
                        ["message":["date":old ? 1 : now,"chat":["type":group ? "group":"private","id":id],
                                    "from":["id":id,"is_bot":isBot],"text":"/start "+(wrong ? "other":link.value)]]
                    }
                    let updates = [update(8,group:true), update(9,isBot:true), update(10,wrong:true), update(11,old:true), update(42)]
                    return reply(request,String(decoding:try JSONSerialization.data(withJSONObject:["ok":true,"result":updates]),as:UTF8.self))
                case "sendMessage":
                    let fields = try JSONDecoder().decode([String:String].self,from:body)
                    precondition(fields == ["chat_id":"42","text":"Touken\n5%"])
                    return reply(request,#"{"ok":true,"result":{"chat":{"type":"private","id":42}}}"#)
                default: preconditionFailure()
                }
            default: preconditionFailure()
            }
        })
        // Build the invalid URL with a user component, without an email-like literal in the source archive.
        var userInfoURL=URLComponents(string:"https://api.day.app/"+bark)!
        userInfoURL.user="user"
        for invalid in ["http://api.day.app/"+bark,"https://api.day.app.evil.invalid/"+bark,
                        userInfoURL.string!,"https://api.day.app/"+bark+"/hello?url=https://evil.invalid",
                        "https://api.day.app/a%2Fb","https://api.day.app//"+bark] {
            precondition(AlertTransport.barkDevice(in:invalid)==nil)
            await rejects(transport,.bark,invalid)
        }
        await rejects(transport,.wechat,"sctp123tWrongVersion123")
        _ = try await transport.prepare(.wechat,input:"SCTExample_123-xy") { _ in preconditionFailure() }
        for key in ["SCT","SCT太短",wechat+"/x",wechat+"?x",wechat+"%2F",wechat+"#test","SCT"+String(repeating:"a",count:162)] {
            await rejects(transport,.wechat,key)
        }
        await rejects(transport,.telegram,bot+"?other")
        precondition(AlertTransport.barkDevice(in:bark)==nil)
        precondition(AlertTransport.barkDevice(in:" https://api.day.app/"+bark+"/示例\n")==bark)
        let sampleURL="https://api.day.app/"+bark
        let examples=[
            "curl "+sampleURL+"/示例",
            "curl '"+sampleURL+"/标题/内容?group=sample&ttl=600'",
            "curl -X POST "+sampleURL+" \\\n    -d \"title=title\" \\\n    -d \"body=body\" \\\n    -d \"group=example\" \\\n    -d \"ttl=600\"",
            "curl -X \"POST\" \""+sampleURL+"\" \\\n -H 'Content-Type: application/json; charset=utf-8' \\\n -d $'{\n \"body\":\"Hello\" \n}'",
            "curl -X POST https://api.day.app/push -d '{\"device_key\":\""+bark+"\",\"body\":\"example\"}'"
        ]
        for (i,sample) in examples.enumerated() {
            precondition(AlertTransport.barkDevice(in:sample)==bark,"copy example \(i)")
            let target=try await transport.prepare(.bark,input:sample){_ in preconditionFailure()}
            precondition(target==PushDestination(channel:.bark,key:bark))
        }
        for invalid in ["curl https://api.day.app.example/"+bark,"curl "+sampleURL+" && echo example",
                        "curl "+sampleURL+" "+sampleURL,"curl "+sampleURL+" -d @example",
                        "curl -X POST https://api.day.app/push -d '{\"device_key\":\""+bark+"\",\"device_keys\":[]}'",
                        "curl -X POST https://api.day.app/push -d '{\"device_key\":\""+bark+"\",\"device_key\":\""+bark+"\"}'"] {
            await rejects(transport,.bark,invalid)
        }
        print("PASS Bark copy: GET, multiline POST, JSON, device_key, ambiguous and nonpublic targets rejected")
        let barkTarget = try await transport.prepare(.bark,input:"https://api.day.app/"+bark+"/示例") { _ in preconditionFailure() }
        let wechatTarget = try await transport.prepare(.wechat,input:wechat) { _ in preconditionFailure() }
        let botTarget = try await transport.prepare(.telegram,input:bot) { link.record($0) }
        for target in [barkTarget,wechatTarget,botTarget] {
            let result = await transport.send(target,title:target.channel == .wechat ? "Touken 123456":"Touken",
                                              body:target.channel == .wechat ? "5% &channel=8+" : "5%")
            precondition(result == .accepted)
            let roundtrip = try JSONDecoder().decode(PushDestination.self,from:JSONEncoder().encode(target))
            precondition(roundtrip == target && String(reflecting:target) == "PushDestination(redacted)")
        }
        let hooked = AlertTransport(request: { r in
            if r.url?.lastPathComponent == "getMe" { return botIdentity(r) }
            precondition(r.url?.lastPathComponent == "getWebhookInfo")
            return reply(r,#"{"ok":true,"result":{"url":"https://already.invalid"}}"#)
        })
        await rejects(hooked,.telegram,bot,issue:.busy)
        let occupied = AlertTransport(request: { r in
            switch r.url?.lastPathComponent {
            case "getMe": return botIdentity(r)
            case "getWebhookInfo": return reply(r,#"{"ok":true,"result":{"url":""}}"#)
            case "getUpdates": return reply(r,#"{"ok":false,"error_code":409}"#,status:409)
            default: preconditionFailure()
            }
        })
        do {
            _ = try await occupied.prepare(.telegram,input:bot) { link.record($0) }
            preconditionFailure()
        } catch { precondition(error as? AlertTransport.Issue == .busy) }

        let cancelled = AlertTransport(request: { r in
            switch r.url?.lastPathComponent {
            case "getMe": return botIdentity(r)
            case "getWebhookInfo": return reply(r,#"{"ok":true,"result":{"url":""}}"#)
            default: preconditionFailure("Must not poll after cancellation")
            }
        })
        let task = Task {
            try await cancelled.prepare(.telegram,input:bot) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            _ = try await task.value
            preconditionFailure()
        } catch { precondition(error as? AlertTransport.Issue == .cancelled) }

        let cases: [(PushDestination,String,Int,Bool,PushResult)] = [
            (barkTarget,#"{"code":200}"#,302,false,.unknown),
            (barkTarget,#"{"code":200}"#,200,true,.unknown),
            (barkTarget,#"{"code":500}"#,200,false,.unknown),
            (barkTarget,#"{"code":200}"#,500,false,.unknown),
            (barkTarget,String(repeating:" ",count:270_000) + #"{"code":200}"#,200,false,.unknown),
            (wechatTarget,#"{"code":0,"data":{"errno":1}}"#,200,false,.unknown),
            (wechatTarget,#"{"code":1,"message":"SendKey 无效"}"#,200,false,.invalid),
            (wechatTarget,#"{"code":0,"data":{"errno":1,"error":"频率限制"}}"#,200,false,.limited(3600)),
            (wechatTarget,#"{"code":0}"#,200,false,.unknown),
            (botTarget,#"{"ok":true,"result":{"chat":{"type":"private","id":888}}}"#,200,false,.invalid),
            (botTarget,#"{"ok":false,"error_code":403}"#,403,false,.invalid),
            (botTarget,#"{"ok":false,"error_code":429,"parameters":{"retry_after":46}}"#,429,false,.limited(46))
        ]
        for (target,json,status,other,expected) in cases {
            let stub = AlertTransport(request: { reply($0,json,status:status,other:other) })
            let result = await stub.send(target,title:"test",body:"test")
            precondition(result == expected)
        }
        let offline = AlertTransport(request: { _ in throw URLError(.timedOut) })
        await rejects(offline,.telegram,bot,issue:.unavailable)
        let result = await offline.send(barkTarget,title:"test",body:"test")
        precondition(result == .unknown)
        let broken = PushDestination(channel:.telegram,key:bot+"/arbitrary",chatID:42)
        let blocked = await AlertTransport(request:{ _ in preconditionFailure() }).send(broken,title:"test",body:"test")
        precondition(blocked == .invalid)
        print("PASS offline Bark / WeChat / Telegram requests, target checks, redaction and failure handling")
    }

    private static func botIdentity(_ r: URLRequest) -> (Data,HTTPURLResponse) {
        reply(r,#"{"ok":true,"result":{"id":123456,"is_bot":true,"username":"TestToukenBot"}}"#)
    }

}

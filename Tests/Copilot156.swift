import Darwin
import Foundation


@main enum Copilot156 {
    #if CANDIDATE_TEST
    private actor QuotaFixture {
        private(set) var attempts=0
        func fetch(failure:OnlineIssue) throws ->OnlineReport {
            attempts+=1
            if attempts==1 {throw failure}
            let window=OnlineWindow(label:"Fixture",remaining:0.5,reset:nil,minutes:300)
            return OnlineReport(plan:nil,identity:"fixture",windows:[window],observed:Date())
        }
    }

    @MainActor static func checkCLIRecovery() async throws {
        let tools=try TestInstallation([.copilot,.codex,.antigravity])
        defer {tools.remove()}
        let cases:[(SubscriptionTool,OnlineIssue)]=[
            (.copilot,.unsupportedCLI),(.codex,.unsupportedCLI),(.antigravity,.unsupportedCLI),(.codex,.missingWindowDuration)
        ]
        for (tool,failure) in cases {
            let mock=QuotaFixture()
            let center=AccountCenter(nil,detect:tools.detect,login:{_,_,_ in fatalError("Unexpected sign-in")},
                                     fetch:{_,_ in try await mock.fetch(failure:failure)})
            defer {center.stop()}
            center.connect(tool)
            for _ in 0..<100 where center.state(tool).busy {try await Task.sleep(for:.milliseconds(20))}
            let failed=center.state(tool)
            let reason=failure == .unsupportedCLI ? L("命令行工具无法处理此请求","CLI couldn’t process the request")
                                                  : L("未返回额度周期长度","Quota period length missing")
            precondition(failed.error==failure && !failed.needsLogin && !failed.automatic)
            precondition(failed.settingsStatus(for:tool,at:Date())==reason && reason != OnlineIssue.unsupported.label)
            precondition(failed.refreshTitle==L("更新额度","Refresh Quota"))
            precondition(failed.guidance(for:tool)?.contains(failed.refreshTitle)==true)
            var changed=failed
            changed.accountChanged=true
            precondition(changed.refreshTitle==L("检查原账户","Check Original Account"))
            precondition(changed.guidance(for:tool)?.contains(changed.refreshTitle)==true)
            let expired=OnlineState(tool:tool,enabled:true,error:.expired)
            precondition(expired.needsLogin && expired.refreshTitle==L("检查登录状态","Check Sign-In"))
            center.refreshDue(at:Date().addingTimeInterval(3600))
            precondition(!center.state(tool).busy)
            center.refresh(tool,checkOriginal:true)
            for _ in 0..<100 where center.state(tool).busy {try await Task.sleep(for:.milliseconds(20))}
            let attempts=await mock.attempts
            precondition(attempts==2 && center.state(tool).validWindows(Date()).first?.remaining==0.5)
        }
        print("PASS CLI and quota period diagnostics, sign-in and account recovery actions, manual retry only")
    }
    #endif

    static func main() async throws {
        if let i=CommandLine.arguments.firstIndex(of:"--isolated-cli") {
            let cli=URL(fileURLWithPath:CommandLine.arguments[i+1])
            do {_=try await CopilotOnline.fetch(cli:cli);preconditionFailure()}
            catch OnlineIssue.signedOut {print("PASS isolated official Copilot binary reports signed out via auth.getStatus")}
            return
        }
        #if CANDIDATE_TEST
        try await checkCLIRecovery()
        #endif
        let fm=FileManager.default
        let dir=fm.temporaryDirectory.appendingPathComponent("copilot156-"+UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:dir)}
        let cli=dir.appendingPathComponent("copilot")
        func scenario(_ name:String) throws {
            let source=#"""
            #!/usr/bin/python3 -IB
            import json,sys,os,time
            case="\#(name)"
            assert sys.argv[1:]==['--headless','--no-auto-update','--stdio','--disable-client-telemetry']
            assert not any(k in os.environ for k in ('GITHUB_TOKEN','GH_TOKEN','COPILOT_GITHUB_TOKEN','BROWSER'))
            def send(doc):
                b=json.dumps(dict(jsonrpc='2.0',**doc),ensure_ascii=False).encode()
                sys.stdout.buffer.write(b'Content-Length: %d\r\n\r\n'%len(b)+b)
                sys.stdout.buffer.flush()
            def bucket(v):
                return dict(isUnlimitedEntitlement=False,entitlementRequests=200,remainingPercentage=v)
            for i,method in enumerate(['auth.getStatus','account.getQuota','auth.getStatus'],1):
                header=sys.stdin.buffer.readline()
                if not header:break
                assert sys.stdin.buffer.readline()==b'\r\n'
                payload=json.loads(sys.stdin.buffer.read(int(header.split(b':')[1])))
                assert payload==dict(jsonrpc='2.0',method=method,params={},id=i)
                if case=='slow':time.sleep(5)
                if case=='oversize':
                    sys.stdout.buffer.write(b'Content-Length: 99999999\r\n\r\n')
                    break
                if case=='wrong_id':
                    send(dict(id=99,result={}))
                    break
                send(dict(method='notification',params={'text':'测试'}))
                if i!=2:
                    send(dict(id=i,result=dict(isAuthenticated=case!='anonymous',login='changed' if i==3 and case=='switch' else 'fixture',host='github.com',copilotPlan='individual_pro')))
                elif case=='denied':
                    send(dict(id=i,error=dict(code=-32603,message='Not authenticated. Please authenticate first.')))
                elif case=='unsupported':
                    send(dict(id=i,error=dict(code=-32601,message='Not found')))
                elif case=='invalid_params':
                    send(dict(id=i,error=dict(code=-32602,message='Invalid params')))
                elif case=='expired':
                    send(dict(id=i,error=dict(code=401,message='Expired')))
                elif case=='limited':
                    send(dict(id=i,error=dict(code=429,message='request expired')))
                elif case=='port':
                    send(dict(id=i,error=dict(code=-32603,message='network error connecting to 127.0.0.1:4010')))
                elif case=='certificate':
                    send(dict(id=i,error=dict(code=-32603,message='network: certificate expired')))
                elif case=='session':
                    send(dict(id=i,error=dict(code=-32603,message='Session expired')))
                else:
                    b=bucket(101 if case=='bad' else 12.5)
                    b['resetDate']='2099-01-02T03:04:05.000Z'
                    snaps=dict(premium_interactions=b,chat=bucket(0),completions=bucket(100))
                    if case=='unlimited':snaps=dict(chat=dict(isUnlimitedEntitlement=True,entitlementRequests=-1,remainingPercentage=0))
                    if case=='old':snaps=dict(chat=dict(bucket(88),resetDate='2000-01-02T03:04:05Z'))
                    send(dict(id=i,result=dict(quotaSnapshots=snaps)))
            """#
            try source.write(to:cli,atomically:true,encoding:.utf8)
            try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:cli.path)
        }
        try scenario("good")
        let report=try await CopilotOnline.fetch(cli:cli)
        precondition(report.windows.map(\.remaining)==[0.125,0,1] && report.windows[0].reset != nil && report.windows[1].reset==nil)
        precondition(report.identity != nil && !(report.identity?.contains("fixture") ?? true) && report.plan=="Copilot Pro")
        for (name,issue) in [("anonymous",OnlineIssue.signedOut),("denied",.signedOut),("expired",.expired),
                             ("limited",.rateLimited),("port",.offline),("certificate",.offline),("session",.expired),
                             ("unsupported",.unsupportedCLI),("invalid_params",.unsupportedCLI),
                             ("unlimited",.noQuota),("old",.noQuota),("switch",.changedAccount),("bad",.malformed),
                             ("wrong_id",.malformed),("oversize",.malformed),("slow",.timeout)] {
            try scenario(name)
            do {_=try CopilotOnline.read(cli:cli,timeout:name=="slow" ? 0.4:4);preconditionFailure()}
            catch let e as OnlineIssue {precondition(e==issue,"\(name): \(e)")}
        }
        let task=Task {try await CopilotOnline.fetch(cli:cli)}
        try await Task.sleep(for:.milliseconds(90))
        task.cancel()
        do {_=try await task.value;preconditionFailure()} catch is CancellationError {}
        print("PASS Copilot stdio fixture, quota percentages, resets, identity, unlimited, expired, sign-out, malformed, cap, timeout, cancellation")
    }
}

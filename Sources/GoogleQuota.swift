import Foundation
import Security
import UsageCore
import Darwin

enum GoogleQuota {
    // Homebrew's bin/agy can be an unsigned shell wrapper. Inspect only
    // fixed cask paths and run the actual Google-signed Mach-O directly.
    static func homebrewPaths(prefixes:[String]=["/opt/homebrew","/usr/local"])->[String] {
        prefixes.flatMap { prefix -> [String] in
            let base=prefix+"/Caskroom/antigravity-cli"
            let names=(try? FileManager.default.contentsOfDirectory(atPath:base)) ?? []
            return names.filter{$0.wholeMatch(of:#/[0-9]+(?:\.[0-9]+){2}(?:,[0-9]+)?/#) != nil}
                .sorted{$0.compare($1,options:.numeric) == .orderedDescending}
                .map{base+"/"+$0+"/antigravity"}
        }
    }

    static func trusted(_ tool:SubscriptionTool,_ url:URL,discovery:Bool=false)->Bool {
        guard tool == .antigravity,["agy","antigravity"].contains(url.lastPathComponent) else {return false}
        let rule=#"anchor apple generic and certificate leaf[subject.OU] = "EQHXZ8M8AV" and (identifier "agy" or identifier "cli")"#
        var code:SecStaticCode?, requirement:SecRequirement?
        guard SecStaticCodeCreateWithPath(url as CFURL,[],&code)==errSecSuccess,let code,
              SecRequirementCreateWithString(rule as CFString,[],&requirement)==errSecSuccess,let requirement else {return false}
        // Discovery runs on the main thread. Never skip the full check before execution.
        let flags=discovery ? SecCSFlags(rawValue:kSecCSDoNotValidateExecutable):SecCSFlags()
        return SecStaticCodeCheckValidity(code,flags,requirement)==errSecSuccess
    }

    static func fetch(cli:URL,checkLogin:Bool=false) async throws ->OnlineReport {
        let target=cli.resolvingSymlinksInPath()
        if checkLogin {
            _ = try await command(target,status:true)
        }
        let output=try await command(target,status:false)
        return try antigravity(output)
    }

    private static func command(_ target:URL,status:Bool) async throws ->Data {
        let tool=SubscriptionTool.antigravity
        guard tool.isSafe(target),trusted(tool,target),target.resolvingSymlinksInPath()==target else {throw OnlineIssue.unsafeCLI}
        let result=try await QuotaCommand.run(target,arguments:status ? ["login","--status"]:["usage","--json"],
            environment:["HOME":NSHomeDirectory(),"LANG":"en_US.UTF-8","TMPDIR":NSTemporaryDirectory(),
                         "AGY_CLI_DISABLE_AUTO_UPDATE":"true","PATH":"/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"],
            limit:CLIQuotaReport.limit,timeout:.seconds(23))
        return try checkedOutput(result.output,stderr:result.error,exit:result.exit,status:status)
    }

    static func checkedOutput(_ data:Data,stderr:Data,exit:Int32,status:Bool) throws ->Data {
        let msg=String(decoding:stderr+data,as:UTF8.self).lowercased()
        if exit==0 {
            if status {return Data()}
            if let root=try? JSONSerialization.jsonObject(with:data) as? [String:Any],
               root["status"] as? String == "SUCCESS" {return data}
        }
        if msg.contains("not currently available in your location") {throw OnlineIssue.regionRestricted}
        if msg.contains("too many requests") || msg.range(of:#"\bhttp(?:/\d(?:\.\d)?)?\s+429\b"#,options:.regularExpression) != nil {
            throw OnlineIssue.rateLimited
        }
        if msg.contains("network timeout") || msg.contains("timed out") {throw OnlineIssue.timeout}
        if msg.contains("unknown flag") || msg.contains("unknown command") {throw OnlineIssue.unsupportedCLI}
        if ["sign in","not signed in","login required","not logged in","unauthenticated"].contains(where:msg.contains) {
            throw OnlineIssue.signedOut
        }
        // Usage help may follow a specific sign-in error. Only use it as a fallback.
        if msg.contains("usage: agy") {throw OnlineIssue.unsupportedCLI}
        // A silent status exit means no sign-in. Transport failures also use
        // exit 1, but must not prompt users to authorize a second time.
        if status && exit==1 && msg.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {throw OnlineIssue.signedOut}
        throw exit==0 ? OnlineIssue.malformed:OnlineIssue.unavailable
    }

    static func antigravity(_ data:Data,now:Date=Date()) throws ->OnlineReport {
        guard let body=try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              body["status"] as? String=="SUCCESS",let cmd=body["command"] as? [String:Any],
              cmd["name"] as? String=="usage" else {throw OnlineIssue.malformed}
        guard let report=try? CLIQuotaReport(data,provider:.antigravity,now:now) else {throw OnlineIssue.noQuota}
        let windows=report.windows.map { w -> OnlineWindow in
            let parts=w.label.components(separatedBy:" · ")
            let group=parts.dropLast().joined(separator:" · ")
            let bucket=parts.last!.lowercased()
            let minutes=bucket.contains("week") ? 10080 : (bucket.contains("five hour") || bucket.contains("5 hour") || bucket.contains("5h") ? 300:0)
            let period=minutes==10080 ? L("周额度","Weekly quota"):minutes==300 ? L("5 小时额度","5-hour quota"):parts.last!
            let short=group=="Gemini Models" ? "Gemini" : group=="Claude and GPT models" ? "Claude / GPT":group
            return OnlineWindow(label:(short.isEmpty ? "":short+" · ")+period,remaining:w.remaining,reset:w.reset,minutes:minutes)
        }
        guard Set(windows.map(\.label)).count==windows.count else {throw OnlineIssue.malformed}
        // The CLI does not disclose a verifiable account ID. Never infer it from Gemini Apps.
        return OnlineReport(plan:nil,identity:nil,windows:windows,observed:now)
    }
}

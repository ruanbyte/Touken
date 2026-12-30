import AppKit
#if TOUKEN_SPARKLE
import Sparkle
// A separate test delegate directs only the fixture process to a loopback server.
// Real applications have no URL override and never consult a test preference.
@MainActor final class TestFeed:NSObject,SPUUpdaterDelegate {
    let service=SoftwareUpdates.shared
    var install:Bool {CommandLine.arguments[3]=="install"}
    var retry:Bool {CommandLine.arguments[3]=="retry"}
    var empty:Bool {CommandLine.arguments[3]=="empty"}
    var recovered=false
    var queued=false
    var selected:String?
    var finished=false
    var didLoad=false
    var failed=false
    func feedURLString(for updater:SPUUpdater)->String? {
        let url=CommandLine.arguments[1]
        precondition(url.hasPrefix("http://127.0.0.1:"))
        return recovered ? CommandLine.arguments[4] : url
    }
    func allowedChannels(for updater:SPUUpdater)->Set<String> {service.allowedChannels(for:updater)}
    func updater(_ updater:SPUUpdater,didFinishLoading appcast:SUAppcast) {
        didLoad=true
        service.updater(updater,didFinishLoading:appcast)
    }
    func updater(_ updater:SPUUpdater,shouldProceedWithUpdate item:SUAppcastItem,updateCheck:SPUUpdateCheck) throws {
        if install {
            // Only the disposable bundle may receive this loopback ZIP.
            precondition(item.fileURL?.absoluteString == CommandLine.arguments[1]+".zip")
        } else {
            try service.updater(updater,shouldProceedWithUpdate:item,updateCheck:updateCheck)
        }
    }
    func updater(_ updater:SPUUpdater,didFindValidUpdate item:SUAppcastItem) {
        selected=item.versionString
    }
    func updater(_ updater:SPUUpdater,didFinishUpdateCycleFor check:SPUUpdateCheck,error:Error?) {
        service.updater(updater,didFinishUpdateCycleFor:check,error:error)
        if let issue=error as NSError?,issue.code != 1001 {
            failed=true
            print("Sparkle status",issue.domain,issue.code)
        }
        finished=true
    }
    func updater(_ updater:SPUUpdater,willInstallUpdateOnQuit item:SUAppcastItem,
                 immediateInstallationBlock block:@escaping ()->Void)->Bool {
        let result=service.updater(updater,willInstallUpdateOnQuit:item,immediateInstallationBlock:block)
        precondition(service.queuedVersion==item.versionString && service.locked)
        queued=true
        return result
    }
    func run() throws {
        let updater=SPUUpdater(hostBundle:.main,applicationBundle:.main,userDriver:service.driver,delegate:self)
        if CommandLine.arguments[2]=="installed" {
            precondition(service.channel.rawValue==Bundle.main.object(forInfoDictionaryKey:"ToukenUpdateTrack") as? String)
        } else {
            service.channel=UpdateChannel(rawValue:CommandLine.arguments[2])!
        }
        try updater.start()
        precondition(updater.automaticallyChecksForUpdates && !updater.automaticallyDownloadsUpdates)
        if CommandLine.arguments[3]=="scheduled" {
            updater.checkForUpdatesInBackground()
            let until=Date().addingTimeInterval(6)
            while service.updateVersion == nil && !finished && Date()<until {
                RunLoop.main.run(until:Date().addingTimeInterval(0.05))
            }
            precondition(service.offeredVersion != nil && selected=="168.0.45")
            precondition(updater.sessionInProgress && updater.canCheckForUpdates)
            precondition(!NSApp.windows.contains(where:\.isVisible))
            updater.checkForUpdates()
            RunLoop.main.run(until:Date().addingTimeInterval(0.5))
            precondition(NSApp.windows.contains(where:\.isVisible))
            print("PASS scheduled update is quiet until opened, including during a Sparkle session")
            return
        }
        if install {
            updater.automaticallyChecksForUpdates=true
            updater.automaticallyDownloadsUpdates=true
            updater.checkForUpdatesInBackground()
        } else if retry || empty {updater.checkForUpdates()}
        else {updater.checkForUpdateInformation()}
        func wait() {
            let until=Date().addingTimeInterval(6)
            while !finished && Date()<until {RunLoop.main.run(until:Date().addingTimeInterval(0.05))}
            precondition(finished)
        }
        wait()
        if empty {
            precondition(selected==nil && service.failure != nil && service.checkResult==nil)
            precondition(!service.receivedFeed && service.releaseNotesURL==nil && updater.canCheckForUpdates)
            print("PASS signed empty feed offers retry, no current-version claim")
            return
        }
        if retry {
            precondition(failed && !didLoad && service.failure != nil && service.checkResult==nil)
            precondition(updater.canCheckForUpdates)
            failed=false;finished=false;recovered=true
            updater.checkForUpdates()
            wait()
            precondition(didLoad && !failed && service.failure==nil && selected==nil)
            precondition(service.checkResult==L("已是最新版本。","Touken is up to date."))
            print("PASS failed check, manual retry, verified current version")
            return
        }
        if install {
            print("Queued for install",queued)
            guard queued && selected=="168.0.45" else { exit(4) }
            return
        }
        let result=selected ?? (failed && !didLoad ? "rejected":"none")
        precondition(service.receivedFeed == didLoad)
        print("Probe",service.channel.rawValue,result)
        guard finished, (didLoad || failed), result==CommandLine.arguments[3] else {exit(3)}
        withExtendedLifetime(updater) {}
    }
}
#endif

@main @MainActor enum SoftwareUpdates168 {
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        #if TOUKEN_SPARKLE
        guard let id=Bundle.main.bundleIdentifier,id.hasPrefix("local.touken.updatetest.") else {exit(2)}
        defer {UserDefaults.standard.removePersistentDomain(forName:id)}
        if CommandLine.arguments[1]=="startup" {
            // A private signed build may contain the complete updater and
            // preferences from a previous installation. It must stay offline.
            var disabled=Bundle.main.infoDictionary!
            disabled["ToukenFeedPublished"]=false
            let dormant=SoftwareUpdates(defaults:.standard,info:disabled)
            dormant.automatic=true
            dormant.start {false}
            dormant.check()
            precondition(!dormant.available && !dormant.canCheck && dormant.lastCheck==nil && dormant.failure==nil)
            dormant.automatic=false
            precondition(!SoftwareUpdates(defaults:.standard).automatic)
            UserDefaults.standard.removeObject(forKey:"SUEnableAutomaticChecks")
            let service=SoftwareUpdates.shared
            service.start {false}
            precondition(service.available && service.canCheck && service.automatic && !service.installsAutomatically)
            precondition(service.channel.rawValue==Bundle.main.object(forInfoDictionaryKey:"ToukenUpdateTrack") as? String)
            precondition(UserDefaults.standard.string(forKey:"ToukenUpdateChannel")==service.channel.rawValue)
            // Installing a newer release from the other track must not alter the user's subscription.
            var changed=Bundle.main.infoDictionary!
            changed["ToukenUpdateTrack"]=service.channel == .beta ? "stable":"beta"
            precondition(SoftwareUpdates(defaults:.standard,info:changed).channel==service.channel)
            precondition(!service.receivedFeed && service.releaseNotesURL == nil)
            service.automatic=true
            service.installsAutomatically=true
            precondition(service.installsAutomatically)
            service.automatic=false
            precondition(!service.installsAutomatically && !service.automatic)
            print("PASS Sparkle startup and preferences")
        } else {try TestFeed().run()}
        #else
        let release:[String:Any]=["CFBundleShortVersionString":"0.1.0","CFBundleVersion":"168.0.77","TokenPreviewChannel":"Stable"]
        precondition(UpdatePresentation.sidebarIdentity(release)=="0.1.0 · Stable")
        precondition(UpdatePresentation.sidebarIdentity(["CFBundleVersion":"77"])=="77")
        precondition(UpdatePresentation.sidebarIdentity([:])==nil)
        precondition(UpdatePresentation.identity(release).contains("0.1.0") && UpdatePresentation.identity(release).contains("168.0.77"))
        let id="update-test-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:id)!
        defer {prefs.removePersistentDomain(forName:id)}
        let updates=SoftwareUpdates(defaults:prefs,info:[:])
        precondition(updates.channel == .stable && !updates.automatic && !updates.installsAutomatically)
        precondition(updates.channel.accepts(nil) && !updates.channel.accepts("beta"))
        updates.installsAutomatically=true
        precondition(!updates.installsAutomatically)
        updates.channel = .beta
        updates.automatic=true
        updates.installsAutomatically=true
        let again=SoftwareUpdates(defaults:prefs,info:[:])
        precondition(again.channel == .beta && again.automatic && again.installsAutomatically)
        precondition(again.channel.accepts(nil) && again.channel.accepts("beta") && !again.channel.accepts("other"))
        again.automatic=false
        again.automatic=true
        precondition(!again.installsAutomatically)
        prefs.set("unrecognized",forKey:"ToukenUpdateChannel")
        precondition(SoftwareUpdates(defaults:prefs).channel == .stable)
        var writing=true, count=0
        updates.start {writing}
        updates.check()
        precondition(!updates.available && !updates.canCheck && updates.lastCheck==nil)
        precondition(updates.deferRelaunch {count+=1})
        updates.channel = .stable
        precondition(updates.waiting && count==0 && updates.channel == .beta)
        writing=false
        RunLoop.main.run(until:Date().addingTimeInterval(0.45))
        precondition(!updates.waiting && count==1 && !updates.deferRelaunch {count+=1})
        let base="https://github.com/Example/Touken/releases/download/"
        let package=URL(string:base+"v1.1/Touken-168.0.100.zip")!
        var info:[String:Any]=["CFBundleVersion":"168.0.99","SUPublicEDKey":Data(repeating:1,count:32).base64EncodedString(),
            "SUFeedURL":"https://raw.githubusercontent.com/Example/Touken/updates/appcast.xml",
            "SURequireSignedFeed":true,"SURequireFeedBundleIdentifier":true,"SUVerifyUpdateBeforeExtraction":true,
            "SUSignedFeedFailureExpirationInterval":0,"SUAllowsPackageUpdates":false]
        let source=UpdateSource(info:info)!
        let project=SoftwareUpdates(defaults:prefs,info:info)
        precondition(project.repositoryURL?.absoluteString=="https://github.com/Example/Touken")
        precondition(project.releaseNotesURL==nil && updates.repositoryURL==nil)
        var betaInfo=info
        betaInfo["ToukenUpdateTrack"]="beta"
        betaInfo["ToukenFeedPublished"]=true
        var stableInfo=betaInfo
        stableInfo["ToukenUpdateTrack"]="stable"
        stableInfo["SUEnableAutomaticChecks"]=true
        prefs.removeObject(forKey:"SUEnableAutomaticChecks")
        let fresh=SoftwareUpdates(defaults:prefs,info:stableInfo)
        precondition(fresh.automatic && !fresh.installsAutomatically && fresh.updateVersion==nil)
        fresh.automatic=false
        precondition(!SoftwareUpdates(defaults:prefs,info:stableInfo).automatic)
        precondition(SoftwareUpdates(defaults:prefs,info:betaInfo).channel == .stable)
        prefs.removeObject(forKey:"ToukenUpdateChannel")
        precondition(SoftwareUpdates(defaults:prefs,info:stableInfo).channel == .stable)
        var dormant=betaInfo
        dormant["ToukenFeedPublished"]=false
        precondition(SoftwareUpdates(defaults:prefs,info:dormant).channel == .stable)
        dormant=betaInfo
        dormant["SURequireSignedFeed"]=false
        precondition(SoftwareUpdates(defaults:prefs,info:dormant).channel == .stable)
        let firstBeta=SoftwareUpdates(defaults:prefs,info:betaInfo)
        precondition(firstBeta.channel == .beta && firstBeta.channel.accepts(nil) && firstBeta.channel.accepts("beta"))
        firstBeta.channel = .stable
        let optedOut=SoftwareUpdates(defaults:prefs,info:betaInfo)
        precondition(optedOut.channel == .stable)
        optedOut.channel = .beta
        precondition(SoftwareUpdates(defaults:prefs,info:stableInfo).channel == .beta)
        prefs.set(source.feed,forKey:"ToukenVerifiedUpdateFeed")
        precondition(SoftwareUpdates(defaults:prefs,info:info).receivedFeed)
        prefs.set("different",forKey:"ToukenVerifiedUpdateFeed")
        precondition(!SoftwareUpdates(defaults:prefs,info:info).receivedFeed)
        precondition(source.accepts(package:package,version:"168.0.100"))
        for value in ["168.0.99","168.0.98","168.0.0100","168.0.100-beta","169.0","169.0.1.1"] {
            precondition(!source.accepts(package:package,version:value))
        }
        for url in [base+"../x.zip",base+"v1/%2e%2e.zip",base+"v2/file.zip?token=1",base+"v2/file.pkg",
                    "https://github.com/Else/Touken/releases/download/v2/file.zip",
                    "https://github.com.example.org/Example/Touken/releases/download/v2/file.zip"] {
            precondition(!source.accepts(package:URL(string:url),version:"168.0.100"))
        }
        for key in ["SURequireSignedFeed","SUVerifyUpdateBeforeExtraction","SURequireFeedBundleIdentifier"] {
            var invalid=info;invalid[key]=false
            precondition(UpdateSource(info:invalid)==nil)
        }
        info["SUFeedURL"]="https://untrusted.invalid/Example/Touken/updates/appcast.xml"
        precondition(UpdateSource(info:info)==nil)
        print("PASS stable, beta, persistence, offline mode, deferred restart, pinned origin, downgrade checks")
        #endif
    }
}

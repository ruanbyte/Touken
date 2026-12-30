import AppKit
import Observation
import UsageCore
#if TOUKEN_SPARKLE
import Combine
import Sparkle
#endif

// Sparkle always includes untagged items. "stable" must never be a named channel.
enum UpdateChannel:String, CaseIterable {
    case stable, beta
    var allowed:Set<String> { self == .beta ? ["beta"] : [] }
    func accepts(_ tag:String?) -> Bool { tag.map(allowed.contains) ?? true }
}

// Only accept release archives from the same GitHub repository as the signed feed.
// Neither a preference, a URL handler nor a command-line argument can select a feed.
struct UpdateSource {
    let feed:String
    let repository:String
    let build:String
    var releases:URL? { URL(string:repository+"/releases") }
    static func matches(_ value:String,_ regex:String)->Bool {
        guard let range=value.range(of:regex,options:.regularExpression) else {return false}
        return range == value.startIndex..<value.endIndex
    }
    static func isVersion(_ text:String)->Bool {
        matches(text,#"[0-9]+\.[0-9]+\.[0-9]+"#) && text.split(separator:".").allSatisfy { part in
            guard let value=UInt32(part) else {return false}
            return String(value)==part
        }
    }
    init?(info:[String:Any]) {
        guard let feed=info["SUFeedURL"] as? String,
              Self.matches(feed,#"https://raw\.githubusercontent\.com/[A-Za-z0-9][A-Za-z0-9-]{0,38}/Touken/updates/appcast\.xml"#),
              let key=info["SUPublicEDKey"] as? String, Data(base64Encoded:key)?.count==32,
              let version=info["CFBundleVersion"] as? String, Self.isVersion(version),
              info["SURequireSignedFeed"] as? Bool == true,
              info["SURequireFeedBundleIdentifier"] as? Bool == true,
              info["SUVerifyUpdateBeforeExtraction"] as? Bool == true,
              info["SUSignedFeedFailureExpirationInterval"] as? Int == 0,
              info["SUAllowsPackageUpdates"] as? Bool == false else {return nil}
        self.feed=feed
        repository="https://github.com/"+String(feed.split(separator:"/")[2])+"/Touken"
        build=version
    }
    func isReleasePackage(_ package:URL?)->Bool {
        let prefix=repository+"/releases/download/"
        guard let text=package?.absoluteString,text.hasPrefix(prefix) else {return false}
        return Self.matches(String(text.dropFirst(prefix.count)),#"[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*\.zip"#)
    }
    func accepts(package:URL?,version:String)->Bool {
        isReleasePackage(package) && Self.isVersion(version) && version.compare(build,options:.numeric) == .orderedDescending
    }
}

@MainActor @Observable final class SoftwareUpdates:NSObject {
    static let shared=SoftwareUpdates(defaults:.standard)
    @ObservationIgnored private let defaults:UserDefaults
    @ObservationIgnored private let source:UpdateSource?
    @ObservationIgnored private let published:Bool
    @ObservationIgnored private var shouldWait:()->Bool = {false}
    @ObservationIgnored private var hasShortcut:()->Bool = {true}
    @ObservationIgnored private var started=false
    private(set) var available=false
    private(set) var canCheck=false
    private(set) var busy=false
    private(set) var waiting=false
    private(set) var queuedVersion:String?
    private(set) var offeredVersion:String?
    var updateVersion:String? {offeredVersion ?? queuedVersion}
    // A scheduled offer is still an active Sparkle session. It can be
    // brought to the front even while changing preferences is unsafe.
    var canOpen:Bool {available && canCheck && !waiting && (!busy || updateVersion != nil)}
    var locked:Bool {busy || waiting || queuedVersion != nil}
    private(set) var lastCheck:Date?
    private(set) var failure:String?
    private(set) var checkResult:String?
    // The project homepage comes from the bundled configuration. Release
    // links still require a verified update feed.
    var repositoryURL:URL? {source.flatMap {URL(string:$0.repository)}}
    private(set) var receivedFeed:Bool
    var releaseNotesURL:URL? { available && receivedFeed ? source?.releases:nil }
    private var selected:UpdateChannel
    private var checks:Bool
    private var downloads:Bool
    private static let channelKey="ToukenUpdateChannel"

    init(defaults:UserDefaults,info:[String:Any]=Bundle.main.infoDictionary ?? [:]) {
        self.defaults=defaults
        source=UpdateSource(info:info)
        published=info["ToukenFeedPublished"] as? Bool == true
        receivedFeed=source.map { defaults.string(forKey:"ToukenVerifiedUpdateFeed") == $0.feed } ?? false
        // Only a configured public build can enroll a new installation in Beta.
        // Preserve a saved choice even when the installed build changes tracks.
        if let saved=defaults.object(forKey:Self.channelKey) {
            selected=(saved as? String).flatMap(UpdateChannel.init) ?? .stable
        } else {
            selected=published && source != nil && info["ToukenUpdateTrack"] as? String == "beta" ? .beta:.stable
        }
        let initialChecks = defaults.object(forKey:"SUEnableAutomaticChecks") as? Bool
            ?? (published && source != nil && info["SUEnableAutomaticChecks"] as? Bool == true)
        checks=initialChecks
        downloads=initialChecks && defaults.bool(forKey:"SUAutomaticallyUpdate")
        super.init()
    }

    var channel:UpdateChannel {
        get {selected}
        set {
            guard !locked,newValue != selected else {return}
            selected=newValue
            checkResult=nil
            defaults.set(newValue.rawValue,forKey:Self.channelKey)
            #if TOUKEN_SPARKLE
            if available {updater.resetUpdateCycleAfterShortDelay()}
            #endif
        }
    }
    var automatic:Bool {
        get {checks}
        set {
            guard !locked else {return}
            if !newValue {installsAutomatically=false}
            checks=newValue
            #if TOUKEN_SPARKLE
            if available {updater.automaticallyChecksForUpdates=newValue; return}
            #endif
            // Save an explicit choice even before the first signed release.
            defaults.set(newValue,forKey:"SUEnableAutomaticChecks")
        }
    }
    var installsAutomatically:Bool {
        get {checks && downloads}
        set {
            guard !locked else {return}
            downloads=checks && newValue
            #if TOUKEN_SPARKLE
            if available {updater.automaticallyDownloadsUpdates=downloads; return}
            #endif
            defaults.set(downloads,forKey:"SUAutomaticallyUpdate")
        }
    }

    #if FIRST_RUN_TEST && !TOUKEN_SPARKLE
    // Exercise the actual preference bindings on an isolated, offline UI fixture.
    private(set) var testOpens=0
    func showOfflineTestControls(offer:String?=nil) {
        precondition(source == nil && !started && defaults !== UserDefaults.standard)
        available=true
        canCheck=true
        busy=offer != nil
        offeredVersion=offer
    }
    #endif

    func start(hasShortcut:@escaping ()->Bool = {true},whileBusy:@escaping ()->Bool) {
        self.hasShortcut=hasShortcut
        shouldWait=whileBusy
        guard !started else {return}
        started=true
        // A configured URL can precede the first public feed. Never start
        // Sparkle's scheduler on those builds, even with saved opt-in.
        guard published else {return}
        guard source != nil else {failure=L("无法验证更新配置，已停止检查。","Can’t verify update settings. Checks have stopped.");return}
        #if TOUKEN_SPARKLE
        do { try updater.start() }
        catch {failure=L("更新服务无法启动，请重新打开 Touken。","Couldn’t start the updater. Reopen Touken.");return}
        if defaults.object(forKey:Self.channelKey)==nil {
            defaults.set(selected.rawValue,forKey:Self.channelKey)
        }
        available=true
        observe(updater,\.canCheckForUpdates,\.canCheck)
        observe(updater,\.sessionInProgress,\.busy)
        observe(updater,\.lastUpdateCheckDate,\.lastCheck)
        observe(updater,\.automaticallyChecksForUpdates,\.checks)
        observe(updater,\.automaticallyDownloadsUpdates,\.downloads)
        #else
        failure=L("此构建没有包含更新组件。","This build doesn’t include the updater.")
        #endif
    }

    func check() {
        guard canOpen else {return}
        #if TOUKEN_SPARKLE
        failure=nil
        checkResult=nil
        updater.checkForUpdates()
        #elseif FIRST_RUN_TEST
        testOpens+=1
        #endif
    }

    // Defer the actual restart, rather than interrupt a write or discard an editor.
    func deferRelaunch(_ install:@escaping ()->Void)->Bool {
        guard shouldWait() else {return false}
        waiting=true
        Task { @MainActor in
            while self.shouldWait() {try? await Task.sleep(for:.milliseconds(300))}
            self.waiting=false
            install()
        }
        return true
    }

    #if TOUKEN_SPARKLE
    @ObservationIgnored lazy var driver=UpdateDriver(hostBundle:.main,delegate:self)
    @ObservationIgnored private lazy var updater=SPUUpdater(hostBundle:.main,applicationBundle:.main,
        userDriver:driver,delegate:self)
    @ObservationIgnored private var subscriptions=Set<AnyCancellable>()
    private func observe<T>(_ updater:SPUUpdater,_ key:KeyPath<SPUUpdater,T>,_ target:ReferenceWritableKeyPath<SoftwareUpdates,T>) {
        updater.publisher(for:key).sink { [weak self] value in self?[keyPath:target]=value }.store(in:&subscriptions)
    }
    #endif
}

#if TOUKEN_SPARKLE
// Settings displays the check outcome and retry button. Leave the actual
// update, verification and installation dialogs to Sparkle.
@MainActor final class UpdateDriver:SPUStandardUserDriver {
    fileprivate var loadedThisCycle=false
    fileprivate var foundInstalledBuild=false
    override func showUpdateNotFoundWithError(_ error:Error,acknowledgement:@escaping ()->Void) {
        acknowledgement()
    }
    override func showUpdaterError(_ error:Error,acknowledgement:@escaping ()->Void) {
        let issue=error as NSError
        if !loadedThisCycle && (issue.domain==NSURLErrorDomain ||
            (issue.domain==SUSparkleErrorDomain && [1000,1002,1004,2001].contains(issue.code))) {
            acknowledgement()
        } else {super.showUpdaterError(error,acknowledgement:acknowledgement)}
    }
}

extension SoftwareUpdates:@MainActor SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders:Bool {true}
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update:SUAppcastItem,andInImmediateFocus immediateFocus:Bool)->Bool {
        // Keep Sparkle's own reminder when the dashboard cannot show the offer.
        update.isCriticalUpdate || !hasShortcut()
    }
    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate:Bool,forUpdate update:SUAppcastItem,state:SPUUserUpdateState) {
        guard !state.userInitiated, channel.accepts(update.channel),
              source?.accepts(package:update.fileURL,version:update.versionString)==true else {return}
        offeredVersion=update.displayVersionString
    }
    func standardUserDriverWillFinishUpdateSession() {
        offeredVersion=nil
    }
}

extension SoftwareUpdates:SPUUpdaterDelegate {
    func feedURLString(for updater:SPUUpdater)->String? {source?.feed}
    func allowedChannels(for updater:SPUUpdater)->Set<String> {channel.allowed}
    func updater(_ updater:SPUUpdater,didFinishLoading appcast:SUAppcast) {
        guard let source else {return}
        // A signed but empty feed says nothing about the installed version.
        // Compare only releases from this repository and the selected channel.
        let releases=appcast.items.filter {
            UpdateChannel.beta.accepts($0.channel) && UpdateSource.isVersion($0.versionString) &&
            source.isReleasePackage($0.fileURL) && $0.contentLength>0
        }
        driver.loadedThisCycle = !releases.isEmpty
        driver.foundInstalledBuild=releases.contains {channel.accepts($0.channel) && $0.versionString==source.build}
        guard driver.loadedThisCycle, !receivedFeed else {return}
        receivedFeed=true
        defaults.set(source.feed,forKey:"ToukenVerifiedUpdateFeed")
    }

    func updater(_ updater:SPUUpdater,shouldProceedWithUpdate item:SUAppcastItem,updateCheck:SPUUpdateCheck) throws {
        guard channel.accepts(item.channel),source?.accepts(package:item.fileURL,version:item.versionString)==true else {
            throw NSError(domain:"Touken.Update",code:1,userInfo:[NSLocalizedDescriptionKey:L("更新渠道、版本或下载地址不匹配，已停止更新。","Update stopped. The channel, version, or download address didn’t match.")])
        }
        do {
            for url in [Bundle.main.bundleURL,FileManager.default.temporaryDirectory] {
                try UpgradeSafety.checkSpace(bytes:item.contentLength,free:UpgradeSafety.available(at:url))
            }
        } catch {
            throw NSError(domain:"Touken.Update",code:2,userInfo:[NSLocalizedDescriptionKey:L("无法确认更新所需的磁盘空间，请检查剩余空间。","Check how much disk space is available for the update.")])
        }
    }
    func updater(_ updater:SPUUpdater,willInstallUpdateOnQuit item:SUAppcastItem,
                 immediateInstallationBlock block:@escaping ()->Void)->Bool {
        // Sparkle will install on exit even if a user later changes channels.
        // Keep the active selection visible and locked until the app restarts.
        queuedVersion=item.versionString
        return false
    }
    func updater(_ updater:SPUUpdater,shouldPostponeRelaunchForUpdate item:SUAppcastItem,
                 untilInvokingBlock installHandler:@escaping ()->Void)->Bool {
        deferRelaunch(installHandler)
    }
    func updater(_ updater:SPUUpdater,didFinishUpdateCycleFor updateCheck:SPUUpdateCheck,error:Error?) {
        defer {driver.loadedThisCycle=false;driver.foundInstalledBuild=false}
        offeredVersion=nil
        checkResult=nil
        failure=nil
        guard let issue=error as NSError? else {return}
        queuedVersion=nil
        if issue.domain == SUSparkleErrorDomain {
            if [4007,4008].contains(issue.code) {return}
            if issue.code==1001, driver.loadedThisCycle {
                let reason=(issue.userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber)?.int32Value
                checkResult=driver.foundInstalledBuild && reason==SPUNoUpdateFoundReason.onLatestVersion.rawValue
                    ? L("已是最新版本。","Touken is up to date.")
                    : L("当前渠道没有适用于此设备的新版本。","No newer version is available for this Mac on this channel.")
                return
            }
        }
        failure=issue.domain=="Touken.Update" ? issue.localizedDescription : L("暂时无法检查更新。","Can’t check for updates right now.")
    }
}
#endif

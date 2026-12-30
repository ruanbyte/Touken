import AppKit
import Combine
import Observation
import UsageCore

// A presence hint is independent of a readable history, a trusted executable
// and quota consent. Never execute a candidate or inspect user sessions here.
@MainActor @Observable final class ToolDiscovery {
    #if CANDIDATE_TEST
    static var shared = ToolDiscovery()
    #else
    static let shared = ToolDiscovery()
    #endif
    // Desktop has no UsageCore provider. Keep it out of provider-indexed arrays.
    nonisolated static let geminiID = Provider.quickConnections.count
    nonisolated static let geminiUsageURL = URL(string:"https://gemini.google.com/usage")!
    private(set) var guidedPaths=[GuidedTool:URL]()
    // A custom terminal launcher is a session-only hint, never authorization.
    // The launch confirmation still checks the resolved path on every use.
    private(set) var selectedPaths=[GuidedTool:URL]()
    @discardableResult func select(_ tool:GuidedTool,cli:URL?)->Bool {
        if let cli {
            guard tool.names.contains(cli.lastPathComponent),CLIPaths.safe(cli) else {return false}
        }
        selectedPaths[tool]=cli
        refresh()
        return true
    }
    private(set) var installed = Set<Int>()
    private(set) var geminiDesktop = false
    private(set) var antigravityVariants = [String]()
    func contains(_ id:Int) -> Bool {
        id == Self.geminiID ? geminiDesktop : installed.contains(id)
    }

    private let home:URL
    private let apps:[URL]
    private var bins:[URL]
    private let extensions:[URL]
    private let useWorkspace:Bool
    @ObservationIgnored private var subscriptions = Set<AnyCancellable>()
    @ObservationIgnored private var watches = [URL:DispatchSourceFileSystemObject]()
    @ObservationIgnored private var pending:Task<Void,Never>?

    init(home:URL = FileManager.default.homeDirectoryForCurrentUser, system:Bool = true) {
        self.home = home
        useWorkspace = system
        apps = [home.appendingPathComponent("Applications")] + (system ? [URL(fileURLWithPath:"/Applications")]:[])
        bins = CLIPaths.bins(home:home,system:system)
        extensions = [".vscode",".vscode-insiders",".vscode-oss"].map{home.appendingPathComponent($0+"/extensions")}
        let notifications = NSWorkspace.shared.notificationCenter
        NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)
            .merge(with:notifications.publisher(for:NSWorkspace.didLaunchApplicationNotification),
                   notifications.publisher(for:NSWorkspace.didWakeNotification))
            .receive(on:DispatchQueue.main)
            .sink { [weak self] _ in self?.schedule() }.store(in:&subscriptions)
        refresh()
    }

    deinit {
        pending?.cancel()
        for source in watches.values {source.cancel()}
    }

    private func schedule() {
        pending?.cancel()
        pending = Task { [weak self] in
            do {try await Task.sleep(for:.milliseconds(300))} catch {return}
            self?.refresh()
        }
    }

    // Listen only for changes to immediate installation directory entries.
    // Reopening settings or bringing the app forward also catches new roots.
    private func watch(_ directory:URL) {
        guard watches[directory] == nil else {return}
        let fd = open(directory.path,O_EVTONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else {return}
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,
            eventMask:[.write,.rename,.delete,.revoke],queue:.main)
        source.setCancelHandler {close(fd)}
        source.setEventHandler { [weak self] in
            guard let self,let current=self.watches[directory] else {return}
            if !current.data.isDisjoint(with:[.rename,.delete,.revoke]) {
                current.cancel()
                self.watches[directory]=nil
            }
            self.schedule()
        }
        watches[directory]=source
        source.activate()
    }

    func refresh() {
        let fm=FileManager.default
        func executable(_ url:URL)->Bool {
            var isDir:ObjCBool=false
            return fm.fileExists(atPath:url.path,isDirectory:&isDir) && !isDir.boolValue && fm.isExecutableFile(atPath:url.path)
        }
        func app(_ name:String,_ id:String?=nil)->Bool {
            func matches(_ url:URL)->Bool {
                guard let bundle=Bundle(url:url), let exe=bundle.executableURL, executable(exe) else {return false}
                return id == nil || bundle.bundleIdentifier == id
            }
            if apps.contains(where:{matches($0.appendingPathComponent(name+".app"))}) {return true}
            guard useWorkspace, let id,
                  let url=NSWorkspace.shared.urlForApplication(withBundleIdentifier:id),
                  !url.pathComponents.contains(".Trash"), !url.path.hasPrefix("/Volumes/") else {return false}
            return matches(url)
        }
        bins=CLIPaths.bins(home:home,system:useWorkspace)
        func command(_ name:String)->Bool {bins.contains {executable($0.appendingPathComponent(name))}}
        for directory in apps + bins + extensions {watch(directory)}
        for path in [".grok/bin",".opencode/bin",".claude/local",".nvm/versions/node"] {watch(home.appendingPathComponent(path))}
        var eligible=[GuidedTool:URL]()
        for tool in GuidedTool.allCases {
            if let url=selectedPaths[tool],CLIPaths.safe(url) {
                eligible[tool]=url
            } else {
                selectedPaths.removeValue(forKey:tool)
                eligible[tool]=tool.paths(home:home,system:useWorkspace).first(where:CLIPaths.safe)
            }
        }
        if guidedPaths != eligible {guidedPaths=eligible}
        var found=Set<Provider>()
        if command("codex") || app("Codex") || apps.contains(where:{
            executable($0.appendingPathComponent("ChatGPT.app/Contents/Resources/codex-cli/bin/codex"))
        }) {found.insert(.codex)}
        if command("claude") || executable(home.appendingPathComponent(".claude/local/claude")) {found.insert(.claude)}
        if command("grok") || app("Grok Build") || executable(home.appendingPathComponent(".grok/bin/grok")) {found.insert(.grokBuild)}
        if command("gemini") {found.insert(.gemini)}
        var variants=[String]()
        if app("Antigravity","com.google.antigravity") {variants.append("Antigravity")}
        if app("Antigravity IDE","com.google.antigravity-ide") {variants.append("Antigravity IDE")}
        if command("agy") {variants.append("Antigravity CLI")}
        if !variants.isEmpty {found.insert(.antigravity)}
        if command("opencode") || app("OpenCode") || executable(home.appendingPathComponent(".opencode/bin/opencode")) {found.insert(.opencode)}
        if command("copilot") {found.insert(.copilot)}
        if command("cline") {found.insert(.cline)}
        if command("kilo") || command("kilocode") {found.insert(.kilo)}
        for folder in extensions {
            guard let names=try? fm.contentsOfDirectory(atPath:folder.path) else {continue}
            for tool in [Provider.cline,.kilo] {
                guard let id=tool.taskExtensionID else {continue}
                if names.contains(where:{name in
                    let versioned=name.hasPrefix(id+"-") && name.dropFirst(id.count+1).first?.isNumber == true
                    return (name == id || versioned) && fm.fileExists(atPath:folder.appendingPathComponent(name+"/package.json").path)
                }) {found.insert(tool)}
            }
        }
        let indices=Set(Provider.quickConnections.indices.filter{found.contains(Provider.quickConnections[$0])})
            .union(eligible.keys.map(\.rawValue))
        let desktop=app("Gemini","com.google.GeminiMacOS")
        if installed != indices {installed=indices}
        if geminiDesktop != desktop {geminiDesktop=desktop}
        if antigravityVariants != variants {antigravityVariants=variants}
    }
}

func quotaTitle(_ id:Int)->String {
    id == ToolDiscovery.geminiID ? "Gemini":clients[id]
}

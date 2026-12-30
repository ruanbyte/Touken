import AppKit
import UsageCore

@main @MainActor enum Discovery152 {
    enum Failure:Error {case timeout(String)}
    static func wait(_ name:String,_ test:()->Bool) async throws {
        for _ in 0..<50 {
            if test() {return}
            try await Task.sleep(for:.milliseconds(50))
        }
        throw Failure.timeout(name)
    }
    static func main() async throws {
        setbuf(stdout,nil)
        let fm=FileManager.default
        let home=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:home,withIntermediateDirectories:true)
        defer {try? fm.removeItem(at:home)}
        func create(_ name:String) throws {
            try fm.createDirectory(at:home.appendingPathComponent(name),withIntermediateDirectories:true)
        }
        func stub(_ path:String) throws {
            let url=home.appendingPathComponent(path)
            try Data("discovery marker".utf8).write(to:url)
            try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:url.path)
        }
        func app(_ name:String,_ id:String) throws {
            let root="Applications/"+name+".app/Contents"
            try create(root+"/MacOS")
            let plist=["CFBundleIdentifier":id,"CFBundleExecutable":"mock","CFBundlePackageType":"APPL"]
            try PropertyListSerialization.data(fromPropertyList:plist,format:.xml,options:0)
                .write(to:home.appendingPathComponent(root+"/Info.plist"))
            try stub(root+"/MacOS/mock")
        }
        try create("Applications")
        try create(".local/bin")
        try create(".gemini/tmp/project/chats")
        try create(".gemini/antigravity/conversations")
        try create(".vscode/extensions/kilocode.kilo-code-other-2.0")
        try stub(".vscode/extensions/kilocode.kilo-code-other-2.0/package.json")
        try create(".local/bin/agy")
        try Data().write(to:home.appendingPathComponent(".local/bin/gemini"))
        let tools=ToolDiscovery(home:home,system:false)
        precondition(tools.installed.isEmpty && !tools.geminiDesktop)
        precondition(ToolMark.provider(-1)==nil && ToolMark.provider(999)==nil)
        precondition(ToolMark.provider(ToolDiscovery.geminiID) == .gemini && ToolMark.provider(3) == .gemini)
        // The same nine marks must work with zero tools installed and after
        // discovery changes. Check the tool-to-file mapping in both appearances.
        let expected:[Provider:String]=[.codex:"codex",.claude:"claude",.grokBuild:"grok",
            .gemini:"gemini",.antigravity:"antigravity",.opencode:"opencode",
            .copilot:"copilot",.cline:"cline",.kilo:"kilo"]
        precondition(Provider.quickConnections.count==9 && Set(Provider.quickConnections)==Set(expected.keys))
        for dark in [false,true] {
            var distinct=Set<Data>()
            for (index,tool) in Provider.quickConnections.enumerated() {
                precondition(ToolMark.provider(index)==tool)
                let suffix=(tool == .opencode || tool == .kilo) ? (dark ? "-dark":"-light"):""
                let file=expected[tool]!+suffix
                guard let url=Bundle.main.url(forResource:file,withExtension:tool == .antigravity ? "png":"svg",subdirectory:"marks"),
                      let original=NSImage(contentsOf:url)?.tiffRepresentation,
                      let image=ToolMark.bundled(tool,dark:dark),image.isValid,
                      let data=image.tiffRepresentation else {preconditionFailure("Missing tool mark "+file)}
                precondition(data==original && distinct.insert(data).inserted,"Incorrect or duplicate mark "+file)
                if tool == .antigravity {precondition(image.representations.first?.pixelsWide==276)}
                if tool == .opencode {precondition(image.size==NSSize(width:240,height:300))}
                if tool == .kilo {precondition(image.size==NSSize(width:512,height:512))}
            }
        }
        let copilot=ToolMark.bundled(.copilot,dark:false)!
        let cline=ToolMark.bundled(.cline,dark:true)!
        try app("ChatGPT","wrong.bundle")
        try app("Claude","com.anthropic.claudefordesktop")
        try app("CodeBurnMenubar","org.agentseal.codeburn-menubar")
        let resources="Applications/CodeBurnMenubar.app/Contents/Resources/CodeBurnMenubar_CodeBurnMenubar.bundle/Contents/Resources"
        try create(resources)
        try Data("<svg/>".utf8).write(to:home.appendingPathComponent(resources+"/provider-grok.svg"))
        try Data("<svg/>".utf8).write(to:home.appendingPathComponent(resources+"/provider-copilot.svg"))
        try app("GitHub Copilot for Xcode","com.github.CopilotForXcode")
        tools.refresh()
        precondition(tools.installed.isEmpty && ToolMark.bundled(.copilot,dark:false) === copilot)
        print("PASS nine distinct light and dark marks offline, unaffected by local apps and replacement graphics")
        print("PASS history folders, non-executables and CLI-named directories do not imply installation")
        try app("Gemini","com.google.GeminiMacOS")
        try create("Applications/Gemini.app/Contents/Helpers")
        try stub("Applications/Gemini.app/Contents/Helpers/agy")
        try await wait("Gemini desktop") {tools.contains(ToolDiscovery.geminiID)}
        precondition(tools.installed.isEmpty)
        try app("Antigravity","com.google.antigravity")
        try app("Antigravity IDE","com.google.antigravity-ide")
        try await wait("two apps grouped") {tools.antigravityVariants == ["Antigravity","Antigravity IDE"]}
        precondition(tools.installed==[4])
        print("PASS added apps while running, Gemini desktop isolated, embedded helper excluded, Antigravity grouped")
        for name in ["gemini","codex","claude","grok","opencode","copilot"] {try stub(".local/bin/"+name)}
        for id in ["saoudrizwan.claude-dev","kilocode.kilo-code"] {
            try create(".vscode/extensions/"+id+"-1.2.3")
            try stub(".vscode/extensions/"+id+"-1.2.3/package.json")
        }
        try await wait("all nine") {tools.installed==Set(0..<9)}
        let icons=".vscode/extensions/saoudrizwan.claude-dev-1.2.3/assets/icons"
        try create(icons)
        let local=home.appendingPathComponent(icons+"/icon.png")
        try fm.createSymbolicLink(at:local,withDestinationURL:home.appendingPathComponent(".local/bin/codex"))
        tools.refresh()
        precondition(ToolMark.bundled(.cline,dark:true) === cline && ToolMark.bundled(.copilot,dark:false) === copilot)
        precondition(tools.contains(3) && tools.geminiDesktop)
        print("PASS nine tools and desktop separately, including Cline and Kilo Code extensions")
        try fm.removeItem(at:home.appendingPathComponent("Applications/Gemini.app"))
        try fm.removeItem(at:home.appendingPathComponent("Applications/Antigravity IDE.app"))
        try fm.removeItem(at:home.appendingPathComponent(".local/bin/gemini"))
        try await wait("removal") {!tools.geminiDesktop && !tools.contains(3) && tools.antigravityVariants==["Antigravity"]}
        precondition(ToolMark.bundled(.gemini,dark:false)?.isValid == true)
        try fm.removeItem(at:home.appendingPathComponent(".local/bin/agy"))
        try stub(".local/bin/agy")
        tools.refresh()
        precondition(tools.antigravityVariants == ["Antigravity","Antigravity CLI"])
        print("PASS uninstalled tools disappear, manual refresh sees CLI immediately")
        try await Task.sleep(for:.milliseconds(500))
        try create(".opencode/bin")
        try stub(".opencode/bin/opencode")
        try fm.removeItem(at:home.appendingPathComponent(".local/bin/opencode"))
        try await Task.sleep(for:.milliseconds(500))
        precondition(tools.contains(5))
        try fm.removeItem(at:home.appendingPathComponent(".opencode/bin/opencode"))
        try await wait("alternate install path") {!tools.contains(5)}
        try create(".grok/bin")
        try fm.removeItem(at:home.appendingPathComponent(".local/bin/grok"))
        try await wait("grok removed") {!tools.contains(2)}
        try fm.removeItem(at:home.appendingPathComponent(".grok/bin"))
        try await Task.sleep(for:.milliseconds(500))
        try create(".grok/bin")
        try stub(".grok/bin/grok")
        NotificationCenter.default.post(name:NSApplication.didBecomeActiveNotification,object:nil)
        try await wait("activation") {tools.contains(2)}
        print("PASS alternate CLI locations and new directory discovered on activation")
        if CommandLine.arguments.contains("--live") {
            let current=ToolDiscovery.shared
            print("Mac installed",current.installed.sorted().map{Provider.quickConnections[$0].rawValue},
                  "desktop",current.geminiDesktop,"variants",current.antigravityVariants)
            let start=Date()
            for _ in 0..<10 {current.refresh()}
            print("Average recheck (ms)",Date().timeIntervalSince(start)*100)
        }
    }
}

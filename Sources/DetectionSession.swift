import AppKit
import Combine

// Only the user's copy/paste actions and the visible, explicitly started
// Smart Clipboard round have access to replies. No model transport lives here.
@MainActor final class DetectionSession:ObservableObject {
    private static let scoring = DispatchQueue(label:"touken.detection.score",qos:.userInitiated)
    private static let chimeKey = "modelDetection.readyChime"
    private let preferences:UserDefaults?
    private let board:NSPasteboard
    private let feedback:DetectionFeedback
    private var expiry:Timer?
    private var timer:Timer?
    private var observed=0
    private var revision=0
    private var usesLibrary=false
    private var sampleVersion:Int?
    private var questions=[DetectionQuestion]()
    private var undo:(index:Int,text:String,version:Int)?
    var openPage:()->Void = {}
    var onReport:(DetectionReport)->Void = {_ in}
    private(set) var roundID=UUID()
    private(set) var last=Date()
    @Published var smart=true {didSet{if !smart && watching {stopSmart()}}}
    @Published var soundOn:Bool {didSet{preferences?.set(soundOn,forKey:Self.chimeKey)}}
    @Published var demo=false
    @Published var target=""
    @Published var source=""
    @Published var current=0
    @Published var saved=[String?](repeating:nil,count:3)
    @Published var sent=false
    @Published var generated=false
    @Published var copied=false
    @Published var warning=""
    @Published var suspect:String?
    @Published var report:DetectionReport?
    @Published var busy=false
    @Published var draft="" {
        didSet {
            if editor && draft != oldValue {warning="";suspect=nil;update()}
        }
    }
    @Published var editor=false
    @Published var simHint=""
    @Published private(set) var watching=false
    @Published private(set) var compact=false
    @Published private(set) var hint=""
    @Published private(set) var promptVersion:Int?
    private(set) var lengths=[Int]()
    var count:Int {saved.compactMap{$0}.count}
    var active:Bool {sent || count>0 || watching || editor || suspect != nil || busy || usesLibrary}
    // A finished report retains the input for review. A partial report still
    // has unanswered prompts, and an unsuccessful analysis can be retried.
    var hasUnfinishedWork:Bool {
        busy || watching || suspect != nil || (editor && !draft.isEmpty) ||
            ((sent || count>0) && (count<saved.count || report==nil))
    }
    var expected:Int {lengths[current]}
    var language:String {questions[current].language}
    var prompt:String {questions[current].text}
    var sample:String {Self.examples.indices.contains(current) ? Self.examples[current]:""}
    var canUndo:Bool {undo != nil}
    var staticExample:Bool {demo && !usesLibrary}
    private static let examples:[String] = {
        guard let first=DetectionQuestion.load([[DetectionReply]].self,"examples.json")?.first,first.count==3 else{return []}
        return first.map {parse($0.text).map(String.init).joined(separator:", ")}
    }()

    init(_ board:NSPasteboard = .general, preferences:UserDefaults? = .standard, ui:PreviewUI? = nil) {
        self.board=board
        let real=board.name == .general
        self.preferences=real ? preferences:nil
        soundOn=preferences?.object(forKey:Self.chimeKey) as? Bool ?? true
        feedback=DetectionFeedback(ui:ui,test:!real)
        generate()
    }

    private func generate() {
        let samples=demo ? Self.examples.map{Self.parse($0).count} : []
        lengths=samples.count==3 ? samples:Array((292...332).shuffled().prefix(3))
        questions=lengths.map(DetectionQuestion.init)
    }
    private func prepare() -> Bool {
        guard !prompt.isEmpty, !demo || !sample.isEmpty else {
            warning=L("题目资源不可用，请重新安装 Touken。","Prompt resources are unavailable. Reinstall Touken.")
            return false
        }
        if usesLibrary || (demo && (sent || count>0)) {return true}
        if DetectionLibrary.shared.ready {
            DetectionLibrary.shared.beginRound()
            usesLibrary=true
        } else if !demo {
            warning=L("请先下载模型指纹库。","Download model fingerprints first.")
            return false
        }
        return true
    }

    // Clipboard noise never extends this deadline.
    func update() {
        last=Date()
        expiry?.invalidate();expiry=nil
        guard active && !busy else{return}
        let deadline=Timer(timeInterval:900,repeats:false){[weak self] _ in
            MainActor.assumeIsolated{self?.expire()}
        }
        expiry=deadline
        RunLoop.main.add(deadline,forMode:.common)
    }
    func expire() {
        if active && !busy && Date().timeIntervalSince(last)>=900 {fresh(expired:true)}
    }
    func stopSmart() {
        watching=false;compact=false;undo=nil;hint="";promptVersion=nil
        timer?.invalidate();timer=nil
        feedback.close()
    }
    func pauseAndOpen() {stopSmart();openPage()}
    private func resetInput() {
        revision+=1
        sent=false;generated=false;copied=false;promptVersion=nil;sampleVersion=nil
        warning="";suspect=nil;simHint="";hint=""
        editor=false;draft="";report=nil;busy=false
    }
    func fresh(demo:Bool?=nil,expired:Bool=false) {
        stopSmart()
        resetInput()
        roundID=UUID()
        if usesLibrary {usesLibrary=false;DetectionLibrary.shared.endRound()}
        if let demo {self.demo=demo}
        current=0
        saved=Array(repeating:nil,count:3)
        generate()
        if expired {
            target="";source=""
            warning=L("闲置 15 分钟后已清除本轮回答。","Replies cleared after 15 minutes of inactivity.")
        }
        update()
    }
    func clear() {fresh(demo:false);source="";target=""}
    func select(_ i:Int) {
        guard saved.indices.contains(i),!busy else{return}
        stopSmart()
        resetInput()
        current=i
        if let text=saved[i] {draft=text;editor=true}
        update()
    }
    func edit() {
        guard !busy else{return}
        stopSmart()
        draft=saved[current] ?? ""
        editor=true;warning="";suspect=nil
        update()
    }
    func cancelEdit() {
        if let next=saved.firstIndex(where:{$0==nil}) {select(next)}
        else {score()}
    }
    func retract(_ i:Int) {
        guard !busy,saved.indices.contains(i) else{return}
        saved[i]=nil
        select(i)
    }
    func swap(_ i:Int,_ j:Int) {
        guard !busy,i != j,saved.indices.contains(i),saved.indices.contains(j),
              let a=saved[i],let b=saved[j] else{return}
        guard Self.parse(a).count>=Reply.minimum(lengths[j]),Self.parse(b).count>=Reply.minimum(lengths[i]) else{
            warning=L("交换后有一份回答过短，请重新复制。","One reply would be too short after swapping. Copy it again.")
            return
        }
        saved.swapAt(i,j)
        cancelEdit()
    }

    private func put(_ text:String)->Bool {
        guard !text.isEmpty else{return false}
        let version=board.clearContents()
        return board.changeCount==version && board.setString(text,forType:.string)
    }
    private func writeQuestion()->Bool {
        promptVersion=nil
        sampleVersion=nil
        guard put(prompt) else{return false}
        let version=board.changeCount
        guard demo || board.string(forType:.string)==prompt,board.changeCount==version else{return false}
        observed=version
        promptVersion=version
        return true
    }
    func copyPrompt() {
        guard !busy,!editor,report==nil,saved[current]==nil,prepare() else{return}
        sent=false;hint=""
        guard writeQuestion() else{
            stopSmart()
            warning=L("请选中题目手动复制。","Select the prompt and copy it manually.")
            update();return
        }
        sent=true;generated=false;copied=false;simHint="";warning="";suspect=nil
        update()
    }
    func recopy() {
        copyPrompt()
        if watching && sent && board.changeCount==promptVersion {
            feedback.show(previous:nil,question:current+1,sound:false)
        }
    }
    func receive() {
        guard demo,!busy,report==nil else{return}
        guard promptVersion==board.changeCount else{
            simHint=L("请先复制当前题目。","Copy the current prompt first.");return
        }
        generated=true;simHint="";update()
    }
    func copySample() {
        guard demo,generated,!busy else{return}
        copied=put(sample)
        sampleVersion=copied ? board.changeCount:nil
        simHint=copied ? "":L("无法写入剪贴板，请重试。","Couldn’t copy the sample. Try again.")
        if watching && copied {checkBoard()}
        update()
    }
    func paste() {
        guard !busy,!watching else{return}
        // Practice uses our own samples. A later clipboard change must
        // never be read, even if the user pastes or has a real library.
        if demo {
            guard copied,sampleVersion==board.changeCount else {
                simHint=L("请重新复制示例回答。","Copy the sample reply again.")
                return
            }
            accept(sample)
            return
        }
        accept(board.string(forType:.string) ?? "")
    }
    // Keep outliers in the numeric reply for review. Dubias scores only 1...355.
    struct Reply {
        let values:[Int]
        let usable:[Int]
        var skipped:Int {values.count-usable.count}
        func meetsMinimum(_ expected:Int)->Bool {usable.count>=Reply.minimum(expected)}
        static func minimum(_ expected:Int)->Int {max(80,(expected*55+99)/100)}
        func scoringText(_ expected:Int)->String {usable.prefix(expected).map(String.init).joined(separator:", ")}
        var text:String {values.map(String.init).joined(separator:", ")}
        init(_ values:[Int]) {
            self.values=values
            usable=values.filter{(1...355).contains($0)}
        }
    }
    var skippedNotice:String? {
        let n=saved.indices.reduce(0){total,i in
            guard let text=saved[i] else{return total}
            let reply=Self.manualReply(text)
            return total+reply.skipped+max(0,reply.usable.count-lengths[i])
        }
        guard n>0 else{return nil}
        return L("评分时跳过 \(n) 个越界或多余的数字。",
                 n==1 ? "Skipped one out-of-range or extra number." : "Skipped \(n) out-of-range or extra numbers.")
    }
    static func parse(_ input:String)->[Int] {manualReply(input).usable}
    static func manualReply(_ input:String)->Reply {
        var best=Reply([]),run=[Int](),token=""
        func finish() {
            if let n=Int(token) {run.append(n)}
            token=""
        }
        func flush() {
            guard !run.isEmpty else{return}
            let reply=Reply(run)
            if reply.usable.count>best.usable.count {best=reply}
            run=[]
        }
        for c in input.unicodeScalars {
            if c.value>=48 && c.value<=57 {token.unicodeScalars.append(c)}
            else {
                finish()
                if c=="-" || c=="−" {token="-"}
                if CharacterSet.letters.contains(c){flush()}
            }
        }
        finish();flush()
        return best
    }
    private func duplicate(_ numbers:[Int])->Int? {
        saved.indices.first(where:{$0 != current && saved[$0].map(Self.parse)==numbers})
    }
    func accept(_ input:String,confirmed:Bool=false) {
        guard !busy,!watching,prepare() else{return}
        defer {update()}
        suspect=nil;warning=""
        guard input.utf8.count<=32000 else {
            warning=L("文本太长，请只复制数字回答。","Text too long. Copy just the numbers.");return
        }
        let reply=Self.manualReply(input),ns=reply.usable
        guard reply.meetsMinimum(expected) else{
            warning=ns.count<10 ? L("请粘贴数字回答，检查是否复制了题目。","Paste the reply, not the prompt.") :
                L("有效数字 \(ns.count) 个，至少需要 \(Reply.minimum(expected)) 个。","\(ns.count) valid numbers. Need at least \(Reply.minimum(expected)).")
            return
        }
        if demo && reply.values != Self.parse(sample) {
            warning=L("练习请使用当前示例回答。","Use the sample reply for this prompt.")
            return
        }
        if !confirmed,let i=duplicate(ns) {
            suspect=input
            warning=L("与第 \(i+1) 题的回答重复，请核对。","This matches reply \(i+1). Check before continuing.")
            return
        }
        let normalized=reply.text
        guard normalized.utf8.count<=32000 else {
            warning=L("文本太长，请只复制数字回答。","Text too long. Copy just the numbers.");return
        }
        saved[current]=normalized
        resetInput()
        if let next=saved.firstIndex(where:{$0==nil}){current=next}
        else{score()}
    }
    func score() {
        guard count>0,!busy,prepare() else{return}
        if watching {stopSmart()}
        let rows=saved.indices.compactMap{i in saved[i].map{DetectionReply(text:Self.manualReply($0).scoringText(lengths[i]),expected_count:lengths[i])}}
        resetInput()
        busy=true
        update()
        let id=revision
        if staticExample {
            finish(DetectionEngine.exampleReport(rows.count),id:id)
            return
        }
        Self.scoring.async { [weak self] in
            let result=autoreleasepool {try? DetectionEngine.analyze(rows)}
            DispatchQueue.main.async { [weak self] in self?.finish(result,id:id) }
        }
    }
    private func finish(_ result:DetectionReport?,id:Int) {
        guard revision==id else{return}
        busy=false
        report=result
        if let result {onReport(result)}
        else {warning=L("本机分析失败。已保留回答，请重试。","Analysis failed. Your replies are still here. Try again.")}
        update()
    }
}

extension DetectionSession {
    var example:Int {0}
    func resume() {startSmart()}
    func startSmart() {
        guard !watching,!busy,!editor,report==nil,count<3,saved[current]==nil else{return}
        guard demo || board.accessBehavior != .alwaysDeny else{
            fallback(L("未获剪贴板权限，请手动粘贴回答。","Clipboard access is off. Paste replies manually."))
            return
        }
        smart=true
        copyPrompt()
        guard sent,promptVersion==board.changeCount else{return}
        watching=true
        compact=true
        feedback.present(self)
        guard feedback.visible else {
            fallback(L("浮窗无法显示，已暂停识别。","The progress window couldn’t open. Smart Clipboard is paused."))
            return
        }
        let poll=Timer(timeInterval:0.08,repeats:true){[weak self] _ in
            MainActor.assumeIsolated{self?.checkBoard()}
        }
        timer=poll
        RunLoop.main.add(poll,forMode:.common)
        update()
    }
    private func fallback(_ message:String) {
        stopSmart()
        smart=false;warning=message
        update()
    }
    func undoLast() {
        guard let lastReply=undo else{return}
        let restored=board.changeCount==lastReply.version && put(lastReply.text)
        retract(lastReply.index)
        smart=false
        warning=restored ?
            L("已撤销并恢复剪贴板。可重新粘贴回答。","Reply removed and clipboard restored. You can paste the reply again.") :
            L("已撤销。剪贴板有新内容，已保留。","Reply removed. Your newer clipboard content was kept.")
    }
    func checkBoard() {
        guard watching else{return}
        if Date().timeIntervalSince(last)>=900 {expire();return}
        guard feedback.visible,!NSApp.isHidden else{stopSmart();return}
        let version=board.changeCount
        guard version != observed else{return}
        if promptVersion != nil {
            promptVersion=nil
            feedback.dismiss()
        }
        let changed=L("剪贴板内容已改变","Clipboard contents changed")
        if hint != changed {hint=changed}
        // Practice mode never inspects data copied outside its sample button.
        if demo && sampleVersion != version {observed=version;return}
        guard let types=board.types,!types.isEmpty else{return}
        observed=version
        let ignored=["org.nspasteboard.ConcealedType","org.nspasteboard.TransientType","org.nspasteboard.AutoGeneratedType"]
        guard types.contains(.string),!types.contains(where:{ignored.contains($0.rawValue)}) else{return}
        let round=roundID, index=current
        let candidate=demo ? sample:board.string(forType:.string)
        guard watching,round==roundID,index==current,board.changeCount==version else{return}
        guard let raw=candidate else{
            fallback(L("无法读取剪贴板，请手动粘贴回答。","Can’t read the clipboard. Paste replies manually."))
            return
        }
        guard raw.utf8.count<=16000 else {
            hint=L("文本太长，请只复制数字","Text too long. Copy only the numbers.");return
        }
        guard let reply=Self.strictReply(raw) else{
            hint=L("未识别，请暂停后手动粘贴","Pause and paste the reply manually")
            return
        }
        let numbers=reply.usable
        guard reply.meetsMinimum(expected) else {
            hint=L("有效数字 \(numbers.count) 个，至少需要 \(Reply.minimum(expected)) 个",
                   "\(numbers.count) valid numbers. Need at least \(Reply.minimum(expected)).")
            return
        }
        if duplicate(numbers) != nil {
            hint=L("已收到这份回答，请复制本题回答","Already received. Copy this prompt’s reply.");return
        }
        let adjacent=zip(numbers,numbers.dropFirst())
        guard Set(numbers).count>=30,
              adjacent.contains(where:{$0<$1}),adjacent.contains(where:{$0>$1}) else{
            hint=L("数字规律明显，请手动核对","Check this pattern before continuing.");return
        }
        guard board.changeCount==version else{return}
        saved[index]=reply.text
        hint="";copied=false;generated=false;simHint=""
        if let next=saved.firstIndex(where:{$0==nil}) {
            current=next;sent=false
            guard board.changeCount==version,writeQuestion(),board.changeCount==promptVersion else {
                fallback(L("回答已收到，请手动复制下一题。","Reply saved. Copy the next prompt manually."));return
            }
            sent=true
            undo=(index,raw,observed)
            update()
            feedback.show(previous:index+1,question:current+1,sound:soundOn)
        } else {
            timer?.invalidate();timer=nil
            watching=false;undo=nil
            score()
        }
    }

    // A permissive parser is useful after an explicit paste. Automatic
    // replacement needs the whole string to be a single numeric answer.
    static func strictReply(_ raw:String)->Reply? {
        var text=raw.trimmingCharacters(in:.whitespacesAndNewlines)
        let fence=String(repeating:"\u{60}",count:3)
        if text.hasPrefix(fence),text.hasSuffix(fence),let line=text.firstIndex(where:\.isNewline),
           [fence,fence+"json",fence+"text"].contains(String(text[..<line])){
            text=String(text[line...].dropLast(3)).trimmingCharacters(in:.whitespacesAndNewlines)
        }
        if text.hasPrefix("[") && text.hasSuffix("]"){text=String(text.dropFirst().dropLast())}
        // Some clients escape Markdown line breaks when copying a list.
        text=text.replacingOccurrences(of:"\\\r\n",with:"\n").replacingOccurrences(of:"\\\n",with:"\n")
        text=text.replacingOccurrences(of:"−",with:"-")
        let tokens=text.split{$0.isWhitespace || ",，、;；".contains($0)}
        guard tokens.count>=20 else{return nil}
        var numbers=[Int]()
        for token in tokens {
            guard let n=Int(token) else{return nil}
            numbers.append(n)
        }
        return Reply(numbers)
    }
}

// Templates from Ikaleio/dubias shared/challenge-browser.js
// faad7e4c3a79715b81864e075ca0a0aa17c3681a under Dubias-LICENSE.txt.
private struct DetectionQuestion {
    struct Parts:Decodable {
        let space,request,rules,start:String
        let openings,actions,endings,separators:[String]
    }
    static func load<T:Decodable>(_ type:T.Type,_ name:String)->T? {
        guard let url=Bundle.main.resourceURL?.appendingPathComponent("DetectionAssets/"+name),
              let data=try? Data(contentsOf:url) else{return nil}
        return try? JSONDecoder().decode(type,from:data)
    }
    static let templates=load([String:Parts].self,"Templates.json") ?? [:]
    let language,text:String
    init(_ count:Int) {
        guard let (key,p)=Self.templates.randomElement(),let opening=p.openings.randomElement(),
              let action=p.actions.randomElement(),let ending=p.endings.randomElement(),
              let separator=p.separators.randomElement() else{
            language="—";text="";return
        }
        language=AppLanguage.locale.localizedString(forLanguageCode:key) ?? key
        let request=p.request.replacingOccurrences(of:"$"+"{action}",with:action)
            .replacingOccurrences(of:"$"+"{count}",with:String(count))
        text=[opening,request,p.rules,ending,separator,p.start].joined(separator:p.space)
    }
}

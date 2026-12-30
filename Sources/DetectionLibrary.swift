import Foundation
import Combine
import Darwin

private final class DetectionTransfer:NSObject,URLSessionTaskDelegate,@unchecked Sendable {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void){
        completionHandler(nil)
    }

    static func fetch(_ path:String,limit:Int,progress:@escaping @Sendable (Double)->Void) async throws -> Data {
        guard let url=URL(string:"https://registry.npmjs.org/lmfpd-data/"+path) else{throw DetectionError.invalid}
        let config=URLSessionConfiguration.ephemeral
        config.urlCache=nil
        config.httpCookieStorage=nil
        config.urlCredentialStorage=nil
        config.timeoutIntervalForRequest=30
        config.timeoutIntervalForResource=120
        let session=URLSession(configuration:config,delegate:DetectionTransfer(),delegateQueue:nil)
        defer{session.invalidateAndCancel()}
        let (stream,response)=try await session.bytes(from:url)
        guard let http=response as? HTTPURLResponse,http.statusCode==200,http.url==url,
              http.expectedContentLength<=limit else{throw DetectionError.interrupted}
        var data=Data()
        let size=http.expectedContentLength>0 ? Int(http.expectedContentLength):limit
        data.reserveCapacity(size)
        for try await byte in stream {
            guard data.count<limit else{throw DetectionError.invalid}
            data.append(byte)
            if data.count%262144==0 {
                try Task.checkCancellation()
                progress(min(1,Double(data.count)/Double(size)))
            }
        }
        try Task.checkCancellation()
        return data
    }
}

@MainActor final class DetectionLibrary:ObservableObject {
    static let shared:DetectionLibrary = {
        #if CANDIDATE_TEST
        if let path=ProcessInfo.processInfo.environment["TOUKEN_DETECTION_TEST_STORE"] {
            precondition(path.hasPrefix("/") && path != "/")
            return DetectionLibrary(folder:URL(fileURLWithPath:path,isDirectory:true),store:nil)
        }
        #endif
        return DetectionLibrary()
    }()
    @Published private(set) var ready=false
    @Published private(set) var loading=false
    @Published private(set) var busy=false
    @Published private(set) var locked=false
    @Published private(set) var pending=false
    @Published private(set) var message=""
    @Published private(set) var progress=0.0
    @Published private(set) var version=DetectionRelease.baseline
    @Published private(set) var count=90
    @Published private(set) var bytes=0
    @Published private(set) var builtAt=""
    @Published private(set) var lastChecked:Date?
    @Published var autoUpdate:Bool {
        didSet{
            store?.set(autoUpdate,forKey:"DetectionLibrary.auto")
            if !autoUpdate && automatic && busy {cancel()}
        }
    }

    private struct Candidate {
        let bank:DetectionBank
        let staged:URL
        let size:Int
    }

    private let folder:URL
    private var file:URL {folder.appendingPathComponent("bank.plist")}
    private let store:UserDefaults?
    private var operation:Task<Void,Never>?
    private var generation=0
    private var waiting:DetectionBank?
    private var automatic=false
    private var checkAfterLoading=false
    private var digest:String?

    init(folder:URL=History.location.appendingPathExtension("fingerprints"),store:UserDefaults? = .standard){
        self.folder=folder
        self.store=store
        autoUpdate=store?.bool(forKey:"DetectionLibrary.auto") ?? false
        lastChecked=store?.object(forKey:"DetectionLibrary.checked") as? Date
        guard FileManager.default.fileExists(atPath:file.path) else{return}
        load()
    }

    #if CANDIDATE_TEST
    func loadTestArchive(_ url:URL) throws {
        precondition(store==nil && !busy && !ready && !locked)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try FileManager.default.copyItem(at:url,to:file)
        load()
    }
    #endif

    private func load(){
        generation+=1
        let id=generation, file=self.file, folder=self.folder
        let floor=store?.string(forKey:"DetectionLibrary.installed") ?? DetectionRelease.baseline
        busy=true
        loading=true
        operation=Task.detached(priority:.userInitiated){[weak self] in
            do {
                try Self.verifyDirectory(folder)
                let values=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
                guard values.isRegularFile==true,values.isSymbolicLink==false,let size=values.fileSize,
                      size<DetectionArchive.limit+128*1024 else{throw DetectionError.invalid}
                let archive=try PropertyListDecoder().decode(DetectionArchive.self,from:Data(contentsOf:file))
                let bank=try archive.open()
                guard bank.version>=floor else{throw DetectionError.invalid}
                await self?.loaded(bank,size:size,id:id)
            }catch{await self?.loaded(nil,size:0,id:id)}
        }
    }
    private func loaded(_ bank:DetectionBank?,size:Int,id:Int){
        guard id==generation else{return}
        busy=false
        loading=false
        operation=nil
        if let bank {
            activate(bank,size:size)
            if checkAfterLoading {entered()}
        }else{
            message=L("本机指纹库无法验证，请重新下载。","The local library couldn’t be verified. Download it again.")
        }
        checkAfterLoading=false
    }

    nonisolated private static func verifyDirectory(_ folder:URL) throws {
        let fd=open(folder.path,O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC | O_RDONLY)
        guard fd>=0 else{throw DetectionError.invalid}
        defer{close(fd)}
        var info=stat()
        guard fstat(fd,&info)==0,info.st_uid==geteuid(),info.st_mode & 0o077==0 else{throw DetectionError.invalid}
    }

    private func activate(_ bank:DetectionBank,size:Int){
        DetectionEngine.activate(bank)
        version=bank.version
        digest=bank.digest
        count=bank.count
        bytes=size
        builtAt=bank.built
        ready=true
    }

    func beginRound(){if ready{locked=true}}
    func endRound(){
        locked=false
        if let bank=waiting{
            pending=false
            waiting=nil
            activate(bank,size:bytes)
            message=L("指纹库已更新。","Library updated.")
        }
    }

    private func install(_ candidate:Candidate){
        // The validated new snapshot is durable immediately. An ongoing
        // round keeps its immutable in-memory copy until endRound().
        guard rename(candidate.staged.path,file.path)==0 else{
            message=L("无法保存指纹库，请检查磁盘空间与权限。","Couldn’t save the library. Check free space and permissions.")
            return
        }
        store?.set(candidate.bank.version,forKey:"DetectionLibrary.installed")
        if locked {
            waiting=candidate.bank
            bytes=candidate.size
            pending=true
            message=L("新指纹库已就绪，下次检测生效。","Update ready. It will apply to your next test.")
        }else{
            activate(candidate.bank,size:candidate.size)
            message=L("指纹库已就绪，可离线检测。","The library is ready for offline use.")
        }
    }

    func entered(){
        if loading {checkAfterLoading=true;return}
        guard autoUpdate, ready, !pending, !busy else{return}
        let previous=store?.object(forKey:"DetectionLibrary.attempt") as? Date ?? .distantPast
        if Date().timeIntervalSince(previous)>=86400 {start(automatic:true)}
    }

    func download(){start()}
    func checkForUpdates(){start()}

    private func start(automatic:Bool=false){
        guard !busy,!pending else{return}
        generation+=1
        self.automatic=automatic
        let id=generation, folder=self.folder
        let current=ready ? version:nil
        let duplicate=store?.string(forKey:"DetectionLibrary.duplicate")
        let floor=store?.string(forKey:"DetectionLibrary.installed") ?? DetectionRelease.baseline
        let previousDigest=digest
        store?.set(Date(),forKey:"DetectionLibrary.attempt")
        busy=true
        progress=0
        message=L("正在检查指纹库…","Checking library…")
        operation=Task.detached(priority:.utility){[weak self] in
            do {
                let metadata=try await DetectionTransfer.fetch("latest",limit:64*1024){_ in}
                let release=try JSONDecoder().decode(DetectionRelease.self,from:metadata)
                try release.verify()
                guard release.version>=floor,release.version >= (current ?? floor) else{throw DetectionError.signature}
                if current==release.version || (previousDigest.map({$0+"@"+release.version==duplicate}) ?? false) {
                    await self?.complete(nil,id:id)
                    return
                }
                await self?.step(0.04,id:id)
                let payload=try await DetectionTransfer.fetch("-/lmfpd-data-\(release.version).tgz",limit:DetectionArchive.limit){[weak self] fraction in
                    Task{@MainActor in self?.step(0.04+0.84*fraction,id:id)}
                }
                await self?.step(0.9,id:id)
                let archive=DetectionArchive(release:release,payload:payload)
                let bank=try archive.open()
                try Task.checkCancellation()
                if bank.digest==previousDigest {
                    await self?.complete(nil,id:id,duplicate:bank.digest+"@"+bank.version)
                    return
                }
                try autoreleasepool {try DetectionEngine.validate(bank)}
                try Task.checkCancellation()
                let encoder=PropertyListEncoder()
                encoder.outputFormat = .binary
                let encoded=try encoder.encode(archive)
                let manager=FileManager.default
                try manager.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                try Self.verifyDirectory(folder)
                let temp=try manager.url(for:.itemReplacementDirectory,in:.userDomainMask,appropriateFor:folder,create:true)
                defer{try? manager.removeItem(at:temp)}
                let staged=temp.appendingPathComponent("candidate.plist")
                try encoded.write(to:staged,options:.withoutOverwriting)
                try Task.checkCancellation()
                let candidate=Candidate(bank:bank,staged:staged,size:encoded.count)
                await self?.complete(candidate,id:id)
            }catch{await self?.failed(error,id:id)}
        }
    }

    private func step(_ value:Double,id:Int){
        guard id==generation,busy,progress<value else{return}
        progress=value
        message=value>=0.9 ? L("正在校验并试算…","Verifying library…"):L("正在下载指纹库…","Downloading library…")
    }

    private func complete(_ candidate:Candidate?,id:Int,duplicate:String?=nil){
        guard id==generation else{return}
        operation=nil
        busy=false
        progress=1
        lastChecked=Date()
        store?.set(lastChecked,forKey:"DetectionLibrary.checked")
        if let duplicate {store?.set(duplicate,forKey:"DetectionLibrary.duplicate")}
        if let candidate {install(candidate)}
        else {message=L("指纹库已是最新版本。","Your library is up to date.")}
    }

    private func failed(_ error:Error,id:Int){
        guard id==generation else{return}
        operation=nil
        busy=false
        progress=0
        let reason:String
        if error is CocoaError {
            reason=L("无法读写指纹库，请检查磁盘空间与文件权限。","Can’t access the library. Check free space and permissions.")
        }else if case DetectionError.incompatible=error {
            reason=L("此版本的指纹库需要更新 Touken。","Update Touken to use this library.")
        }else if error is URLError || (error as? DetectionError) == .interrupted {
            reason=L("下载失败，请检查网络后重试。","Download failed. Check your connection and retry.")
        }else{
            reason=L("指纹库未通过校验，请稍后重试。","Verification failed. Try again later.")
        }
        message=reason+(ready ? L("继续使用原版本。"," Your previous library is still available."):"")
    }

    func cancel(){
        generation+=1
        checkAfterLoading=false
        loading=false
        operation?.cancel()
        operation=nil
        if busy{message=L("已取消。","Canceled.")}
        busy=false
        progress=0
    }

    func remove(){
        guard !locked else{message=L("请先结束本轮检测。","End the current test first.");return}
        cancel()
        pending=false
        waiting=nil
        autoUpdate=false
        do {
            if FileManager.default.fileExists(atPath:file.path) {
                try Self.verifyDirectory(folder)
                // A directory at this path is never a fingerprint archive.
                guard unlink(file.path)==0 || errno==ENOENT else {throw CocoaError(.fileWriteNoPermission)}
            }
        }catch{
            message=L("未能删除指纹库，请检查文件权限。","Couldn’t remove the library. Check file permissions.")
            return
        }
        DetectionEngine.activate(nil)
        ready=false
        version=DetectionRelease.baseline
        count=90
        bytes=0
        digest=nil
        builtAt=""
        message=""
        lastChecked=nil
        for key in ["auto","attempt","checked","installed","duplicate"]{store?.removeObject(forKey:"DetectionLibrary."+key)}
    }

    func wipe(){locked=false;remove()}
}

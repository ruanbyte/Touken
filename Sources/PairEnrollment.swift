import Foundation
import Darwin

struct PairEnrollment:Encodable,Sendable {
    struct Result:Decodable,Sendable {
        let state:String
        var identity:String?,role:String?
        var issue:String? {
            switch state {
            case "paired":return nil
            case "runtime":return L("请安装官方签名的 Node.js 24.2 或更高版本。","Install an officially signed build of Node.js 24.2 or later.")
            case "exists":return L("设备名称或邀请文件已存在。请选择其他名称或位置。","That device name or invitation file already exists. Choose another name or location.")
            case "permissions":return L("无法安全访问配对目录或邀请文件。请选择只有你能读写的本机文件。","Can’t safely access the pairing folder or invitation file. Choose a local file only you can read and write.")
            case "invalid":return L("无法识别邀请。请检查文件、设备名称和保存位置。","Unrecognized invitation. Check the file, device name, and save location.")
            default:return L("未能确认配对结果。请返回设备列表核对，再决定是否重试。","Couldn’t verify pairing. Check the device list before trying again.")
            }
        }
    }
    let folder:String,invitation:String,action:String
}

// Device names stay in the private device directory. Do not include keys
// or per-device data in usage exports, preferences or a history restore.
struct PairLibrary:Sendable {
    let root:URL
    init(home:URL) {
        root=home.appendingPathComponent("Library/Application Support/Token Preview Devices",isDirectory:true)
    }
    static func valid(_ label:String)->Bool {
        !label.isEmpty && label.count<=32 && !label.hasPrefix(".") &&
        label==label.trimmingCharacters(in:.whitespacesAndNewlines) &&
        !label.contains("/") && !label.contains("\\") && !label.contains(":") &&
        !label.unicodeScalars.contains{CharacterSet.controlCharacters.contains($0) || $0.properties.isBidiControl}
    }
    private func privateFolder(_ url:URL)->Bool {
        let fd=open(url.path,O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC | O_RDONLY)
        guard fd>=0 else {return false}
        defer {close(fd)}
        var info=stat()
        return fstat(fd,&info)==0 && info.st_uid==geteuid() && info.st_mode & 0o077==0
    }
    func folders()throws->[URL] {
        var info=stat()
        if lstat(root.path,&info) != 0 && errno==ENOENT {return []}
        guard privateFolder(root) else {throw CocoaError(.fileReadNoPermission)}
        let list=try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)
        return list.filter{item in
            guard Self.valid(item.lastPathComponent),privateFolder(item) else {return false}
            var file=stat()
            return lstat(item.appendingPathComponent("peer.sqlite").path,&file)==0 &&
                file.st_mode & S_IFMT==S_IFREG && file.st_nlink==1 && file.st_uid==geteuid()
        }.sorted{$0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending}
    }
    func add(_ label:String,invitation:URL,create:Bool,setup:ClaudeSetup) async -> PairEnrollment.Result {
        guard Self.valid(label),invitation.isFileURL,root==PairLibrary(home:setup.home).root else {return .init(state:"invalid")}
        guard (mkdir(root.path,0o700)==0 || errno==EEXIST),privateFolder(root) else {return .init(state:"permissions")}
        let folder=root.appendingPathComponent(label,isDirectory:true)
        return await setup.enrollPair(PairEnrollment(folder:folder.path,invitation:invitation.path,action:create ? "create":"join"))
    }
}

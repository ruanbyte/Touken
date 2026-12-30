import Foundation

/// Only aggregate display fields cross from the local helper. The identity is
/// ephemeral and required again for the exact pair the user confirmed.
struct PairReading:Decodable,Sendable {
    enum State:String,Decodable,Sendable {case paired,revoked,unavailable,runtime,changed}
    struct Summary:Decodable,Sendable {
        var local:Int?,other:Int?,overlap:Int?,total:Int?,verified:Int?,conflicts:Int?
        var needsResync:Bool?,incomplete:Bool?
    }
    let state:State
    var identity:String?,role:String?,lastSync:String?,failed:Bool?,summary:Summary?

    static func read(_ folder:URL,_ confirm:String?) async -> Self {
        guard let setup=ClaudeSetup.application else {return Self(state:.unavailable)}
        return await setup.pairReading(folder,confirm)
    }
}

struct PairRequest:Encodable,Sendable {
    let folder:String,confirm:String?
    let action:String
    init?(folder:URL,confirm:String?) {
        guard folder.isFileURL,folder.path.hasPrefix("/"),
              confirm == nil || confirm?.wholeMatch(of:#/[a-f0-9]{64}/#) != nil else {return nil}
        self.folder=folder.path
        self.confirm=confirm
        action=confirm == nil ? "status":"revoke"
    }
}

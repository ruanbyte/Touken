import Foundation
import Darwin

extension ModelEvidenceReport {
    /// Read the selected file once, with no bookmarks, side files or persisted URLs.
    public static func read(_ url: URL) throws -> Self {
        try parse(readFile(url))
    }

    static func readFile(_ url: URL, limit: Int = byteLimit) throws -> Data {
        try SelectedFile.read(url,extension:"json",limit:limit)
    }

    public static let template = """
    {"version":1,"complete":false,"events":[
      {"kind":"request","provider":"openai","account":"A","workspace":"W","agent":"main","threadId":"T","turnId":"1","id":"q1","responseId":"r1","time":1770000000,"model":"gpt-5.4"},
      {"kind":"response","provider":"openai","account":"A","workspace":"W","agent":"main","threadId":"T","turnId":"1","response":{"object":"response","id":"r1","created_at":1770000001,"status":"completed","model":"gpt-5.4"}}
    ]}
    """

    public static let example: Self = {
        // Keep the demo on the same validation path as user-provided data.
        let sample = """
        {"version":1,"complete":true,"events":[
          {"kind":"request","provider":"codex","account":"A","workspace":"W","agent":"main","threadId":"T","turnId":"1","id":"q1","responseId":"r1","time":1770000000,"selection":"auto","model":"gpt-5.4"},
          {"kind":"response","provider":"codex","account":"A","workspace":"W","agent":"main","threadId":"T","turnId":"1","response":{"object":"response","id":"r1","created_at":1770000001,"status":"completed","model":"gpt-5.4"}},
          {"kind":"request","provider":"codex","account":"A","workspace":"W","agent":"main","threadId":"T","turnId":"1","id":"q2","responseId":"r2","time":1770000010,"selection":"auto","model":"gpt-5.4"},
          {"kind":"response","provider":"codex","account":"A","workspace":"W","agent":"main","threadId":"T","turnId":"1","response":{"object":"response","id":"r2","created_at":1770000011,"status":"completed","model":"gpt-5.3-codex"}},
          {"kind":"request","provider":"codex","account":"A","workspace":"W","agent":"main","threadId":"T","turnId":"1","id":"q3","time":1770000020,"model":"gpt-5.4"},
          {"kind":"request","provider":"codex","account":"A","workspace":"W","agent":"sub-1","threadId":"S","turnId":"2","id":"q4","responseId":"r4","time":1770000021,"model":"gpt-5-mini"},
          {"kind":"response","provider":"codex","account":"A","workspace":"W","agent":"sub-1","threadId":"S","turnId":"2","response":{"object":"response","id":"r4","created_at":1770000022,"status":"completed","model":"gpt-5-mini"}},
          {"kind":"model/rerouted","provider":"codex","account":"A","workspace":"W","agent":"main","threadId":"T","turnId":"3","time":1770000030,"fromModel":"gpt-5.4","toModel":"gpt-5.3-codex"},
          {"kind":"accountUsage","provider":"codex","account":"A","workspace":"W","time":1770000100,"model":"gpt-5.4"},
          {"kind":"model/verification","provider":"codex","account":"A","workspace":"W"},
          {"kind":"fallback","provider":"codex","account":"A","workspace":"W","model":"gpt-5.4"}
        ]}
        """
        return try! parse(Data(sample.utf8))
    }()
}

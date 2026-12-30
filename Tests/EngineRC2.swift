import Foundation
import SQLite3
import UsageCore

// Simulate disappearing session quota and an unreadable ledger during a manual recheck.
@main @MainActor enum EngineRC2 {
    enum Failure: Error {case timeout, failed}
    static func wait(_ ready:()->Bool) async throws {
        for _ in 0..<150 {
            if ready() {return}
            try await Task.sleep(for:.milliseconds(50))
        }
        throw Failure.timeout
    }

    static func main() async throws {
        setbuf(stdout,nil)
        let fm=FileManager.default
        let suite="test.engine."+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        let dir=Sample.fixtureRoot.appendingPathComponent(suite)
        let home=dir.appendingPathComponent("home")
        let db=dir.appendingPathComponent("store")
        let file=home.appendingPathComponent(".codex/sessions/rollout-test.jsonl")
        try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        defer {prefs.removePersistentDomain(forName:suite);try? fm.removeItem(at:dir)}
        let now=Date()
        let fmt=ISO8601DateFormatter()
        fmt.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
        let timestamp=fmt.string(from:now)
        let meta="{\"type\":\"session_meta\",\"payload\":{\"id\":\"test\",\"cwd\":\"/synthetic\"}}\n"
        let quota="""
        {"timestamp":"\(timestamp)","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":{"used_percent":5,"window_minutes":300,"resets_at":\(Int(now.timeIntervalSince1970)+3600)}}}}

        """
        let reader=Reader(.codex,home:home)
        try (meta+quota).write(to:file,atomically:true,encoding:.utf8)
        let initial=try reader.read()
        precondition(initial.reading.quota?.report?.windows.isEmpty == false)
        try meta.write(to:file,atomically:true,encoding:.utf8)
        let fresh=try reader.read(force:true)
        let cleared=fresh.changed && fresh.reading.quota == nil
        print("Codex explicit rescan clears removed quota:",cleared)
        let index=clients.firstIndex(of:"Gemini CLI")!
        let tool=clients[index]
        let disabled=Set(clients).subtracting([tool])
        prefs.set(disabled.sorted(),forKey:"pausedSources")
        let session=home.appendingPathComponent(".gemini/tmp/unit/chats/session-example.jsonl")
        try fm.createDirectory(at:session.deletingLastPathComponent(),withIntermediateDirectories:true)
        let log="""
        {"sessionId":"demo","startTime":"\(timestamp)"}
        {"id":"row-1","type":"gemini","timestamp":"\(timestamp)","tokens":{"input":10,"output":5,"cached":2}}

        """
        try log.write(to:session,atomically:true,encoding:.utf8)
        let accounts=AccountCenter(prefs,detect:{_ in nil},fetch:{_,_ in throw Failure.failed})
        let m=Model(preferences:prefs,accounts:accounts)
        m.connect(using:LiveSources(home:home,storage:db,paused:disabled,interval:3600))
        defer {m.disconnect()}
        try await wait {m.connected && !m.loading}
        let history=m.snapshot.history
        precondition(m.snapshot.readings[index].events==1 && history>0)
        let path=db.appendingPathComponent(tool).path
        let marker=db.appendingPathComponent(tool).appendingPathComponent("keep-me")
        try Data("unrelated".utf8).write(to:marker,options:.withoutOverwriting)
        try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:path)
        await m.changeSource(tool,resume:false)
        try await wait {!m.loading}
        precondition(m.clearError && !m.paused.contains(tool) && m.waiting.isEmpty)
        precondition(m.snapshot.readings[index].issues.contains("storage") && m.snapshot.history==history)
        try fm.removeItem(at:marker)
        m.clearError=false
        print("PASS failed automatic clear keeps the last accepted reading and reports storage failure")
        m.recount(index)
        try await wait {!m.loading}
        let blocked=m.snapshot.readings[index]
        precondition(blocked.issues.contains("storage") && blocked.unavailable)
        let kept=blocked.events==1 && m.snapshot.history==history
        print("Recheck reports storage error and retains prior usage:",kept)
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:path)
        m.recount(index)
        try await wait {!m.loading}
        precondition(!m.snapshot.readings[index].unavailable && m.snapshot.history==history)
        await m.changeSource(tool,resume:false,keepHistory:true)
        try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:path)
        await m.changeSource(tool,resume:true)
        try await wait {!m.loading}
        precondition(m.snapshot.readings[index].issues.contains("storage") && m.snapshot.history==0)
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:path)
        m.recount(index)
        try await wait {!m.loading}
        precondition(m.snapshot.history==history)
        print("PASS paused source never resurrects stale rows on a failed resume")
        let moved=try checkMovedSession(home)
        print("Antigravity session rename keeps a healthy source:",moved)
        guard kept && cleared && moved else {throw Failure.failed}
        print("PASS recovery after recheck without duplicates")
    }

    static func checkMovedSession(_ home:URL) throws -> Bool {
        let fm=FileManager.default
        let base=home.appendingPathComponent("Library/Application Support/orca/agy-sessions")
        let folder=base.appendingPathComponent("first/conversations")
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        let file=folder.appendingPathComponent(UUID().uuidString+".db")
        var db:OpaquePointer?
        guard sqlite3_open(file.path,&db)==SQLITE_OK else {throw Failure.failed}
        let rc=sqlite3_exec(db,"""
            CREATE TABLE gen_metadata(idx INTEGER PRIMARY KEY, data BLOB);
            CREATE TABLE steps(idx INTEGER PRIMARY KEY, metadata BLOB);
            INSERT INTO steps VALUES(1,X'0A060880E2CFAA06');
            INSERT INTO gen_metadata VALUES(1,X'0A0F220D10071805200228045A03303031120101');
            """,nil,nil,nil)
        sqlite3_close(db)
        guard rc==SQLITE_OK else {throw Failure.failed}
        let reader=Reader(.antigravity,home:home)
        let first=try reader.read().reading
        precondition(first.total==18 && !first.unavailable)
        let moved=base.appendingPathComponent("second")
        try fm.moveItem(at:folder.deletingLastPathComponent(),to:moved)
        let next=try reader.read().reading
        precondition(next.total==18 && next.events==1)
        let renamed=moved.appendingPathComponent("conversations")
        try fm.setAttributes([.posixPermissions:0o000],ofItemAtPath:renamed.path)
        defer {try? fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:renamed.path)}
        let denied=try reader.read().reading
        precondition(denied.issues.contains("inaccessible") && denied.total==18)
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:renamed.path)
        let restored=try reader.read().reading
        precondition(restored.total==18)
        return !next.unavailable && !restored.unavailable
    }
}

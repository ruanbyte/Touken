import Foundation

@main enum PairAccess168 {
    static func main() async throws {
        let fm=FileManager.default
        let home=Sample.fixtureRoot.appendingPathComponent("Pair ' "+UUID().uuidString)
        try fm.createDirectory(at:home,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:home)}
        let base=URL(fileURLWithPath:fm.currentDirectoryPath).appendingPathComponent("Helpers")
        let resources=ProcessInfo.processInfo.environment["TP_PAIR_RESOURCES"].map{URL(fileURLWithPath:$0)} ?? base
        let setup=ClaudeSetup(home:home,resources:resources.appendingPathComponent("claude"))
        let local=home.appendingPathComponent("A"),other=home.appendingPathComponent("B")
        guard let node=setup.runtime() else {preconditionFailure("Requires signed Node.js 24.2+")}
        // Build the ledgers with the actual local transport. Only the synthetic
        // endpoints and temporary usage files exist during this step.
        let child=Process()
        child.currentDirectoryURL=base
        child.executableURL=node
        child.environment=["HOME":home.path,"PATH":"/usr/bin:/bin"]
        child.arguments=["--input-type=module","--eval",#"""
        import {pair} from './peers/ledger.mjs'
        import {servePeer,syncPeer} from './peers/index.mjs'
        import {writeFileSync} from 'node:fs'
        import {join} from 'node:path'
        const path=name=>join(process.env.HOME,name)
        const host='127.0.0.1'
        pair({state:path('A'),out:path('invitation')})
        pair({state:path('B'),key:path('invitation')})
        pair({state:path('C'),out:path('other-invitation')})
        function event(id,total) {
          return {tool:'codex',id,stableID:true,ownerVerified:true,at:'2026-01-01T00:00:00Z',
            input:total-100,output:100,cacheRead:0,cacheWrite:0,total,session:'PRIVATE',project:'PRIVATE'}
        }
        for(const [name,n] of [['one',80000],['two',40000]])
          writeFileSync(path(name),JSON.stringify({events:[event(name,n),event('same',20000)]}),{mode:0o600})
        const server=await servePeer({state:path('A'),file:path('one'),host,port:0})
        try { await syncPeer({state:path('B'),file:path('two'),host,port:server.address().port}) }
        finally { server.close() }
        """#]
        try child.run()
        child.waitUntilExit()
        precondition(child.terminationStatus==0)
        let original=try Data(contentsOf:home.appendingPathComponent("one"))
        let a=await setup.pairReading(local,nil)
        let b=await setup.pairReading(other,nil)
        guard let identity=a.identity,let second=b.identity else {preconditionFailure("Pair helper \(a.state), \(b.state)")}
        precondition(a.role=="server" && b.role=="client" && identity != second)
        precondition(a.summary?.local==100000 && b.summary?.local==60000 && a.summary?.other==60000)
        precondition(a.summary?.total==140000 && b.summary?.total==140000 && a.summary?.overlap==20000)
        print("PASS signed native helper reads both TLS ledgers, 100000 + 60000 - 20000 = 140000")
        let invalid=await setup.pairReading(other,identity)
        precondition(invalid.state == .changed)
        let old=home.appendingPathComponent("Old")
        try fm.moveItem(at:local,to:old)
        try fm.moveItem(at:home.appendingPathComponent("C"),to:local)
        let stale=await setup.pairReading(local,identity)
        precondition(stale.state == .changed)
        let replacement=await setup.pairReading(local,nil)
        precondition(replacement.state == .paired && replacement.summary==nil && replacement.identity != identity)
        try fm.moveItem(at:local,to:home.appendingPathComponent("C"))
        try fm.moveItem(at:old,to:local)
        let result=await setup.pairReading(local,identity)
        let again=await setup.pairReading(local,nil)
        let retained=await setup.pairReading(other,nil)
        let saved=try Data(contentsOf:home.appendingPathComponent("one"))
        precondition(result.state == .revoked && again.state == .revoked && again.identity==nil && again.summary==nil)
        precondition(retained.identity==second && retained.summary?.total==140000 && original==saved)
        print("PASS wrong target and stale confirmation refused, local revoke preserves remote and source")
    }
}

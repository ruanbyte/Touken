import Foundation
import UsageCore
import SwiftUI
import AppKit

@main enum Pricing168 {
    @MainActor static func main() {
        let interactive=ProcessInfo.processInfo.environment["TP_PRICE_UI"]=="1"
        if interactive {NSApplication.shared.setActivationPolicy(.accessory)}
        Task { @MainActor in
            do {
                try await checkPrices()
                if interactive {try await checkEditor()}
                exit(0)
            } catch {print("FAIL",error);exit(1)}
        }
        if interactive {NSApp.run()} else {dispatchMain()}
    }
    @MainActor static func checkPrices() async throws {
        func event(_ model:String?="gpt-5", at:String="2025-03-01T00:00:00Z",
                   total:Int=1_000_000, read:Int?=900_000, written:Int?=0, output:Int?=0,
                   tool:Provider = .codex, archiveTime:Bool=false, cumulative:CounterRange?=nil) throws -> Event {
            let usage=Usage(id:UUID().uuidString,date:ISO8601DateFormatter().date(from:at)!,
                            project:"sample",session:"sample",model:model,total:total,
                            cached:read,written:written,output:output,cumulative:cumulative)
            var ledger=Ledger()
            try ledger.merge(ParseReport(rows:[usage]),from:tool)
            let row=MeasureRow(ledger.previewRows.first!,DisplayNames(),archiveTime:archiveTime)
            precondition(row.archiveTime==archiveTime && row.cumulative==(cumulative != nil))
            return Event(row:row,client:clients.firstIndex(of:tool.rawValue)!,day:0,minute:0)
        }
        func parse(_ text:String) throws -> LocalPricing {try LocalPricing(data:Data(text.utf8))}
        func reject(_ text:String) {
            do { _=try parse(text); preconditionFailure("Invalid price table accepted") }
            catch {precondition(!error.localizedDescription.contains("PRIVATE"))}
        }
        let standard=LocalPricing.effective(custom:nil)!
        try checkGrokSelections(standard)
        let astra="gpt-6.3-astra"
        let base=try event(astra,total:272_100,read:200_000,written:2_000,output:100)
        let longer=try event(astra,total:272_101,read:200_000,written:2_000,output:100)
        let estimate=standard.value([base])
        precondition(estimate.menuTitle(currency:"USD",incomplete:true).contains("已知"))
        precondition(estimate.equivalent==0.664 && estimate.standardCount==1)
        precondition(abs(estimate.input-0.56)<1e-10 && abs(estimate.cacheWrite-0.02)<1e-10)
        precondition(abs(estimate.output-0.004)<1e-10 && abs(estimate.cacheRead-0.08)<1e-10)
        precondition(standard.value([longer]).equivalent==1.326016)
        // Golden costs from CodeBurn 0.9.29 src/models.ts calculateCost,
        // executed against the same pinned offline price snapshot.
        func cost(_ model:String,_ speed:String,_ input:Int,_ out:Int,_ write:Int,_ read:Int,
                  _ hour:Int?=nil)throws->LocalPricing.Summary {
            let row=try event(model,total:input+out+write+read,read:read,written:write,output:out,
                              tool:model.hasPrefix("claude-") ? .claude:.codex)
            return standard.estimate(row.row,speed:speed,oneHour:hour)
        }
        let fast=standard.estimate(base.row,speed:"fast",oneHour:nil)
        let fastLong=standard.estimate(longer.row,speed:"fast",oneHour:nil)
        precondition(fast.fastCount==1 && fast.equivalent==1.328 && fastLong.equivalent==2.652032)
        let flex=try cost("gpt-5.4","flex",10000,100,0,1000)
        let flexLong=try cost("gpt-5.4","flex",300000,100,0,1000)
        let ultra=try cost("gpt-6.2-astra","ultrafast",10000,100,1000,1000)
        let unpublished=try cost("gpt-5.5","fast",300000,1000,0,2000)
        precondition(flex.flexCount==1 && flex.equivalent==0.01338 && flexLong.equivalent==0.751375)
        precondition(ultra.ultraCount==1 && ultra.equivalent==0.2832)
        // A price in Standard.json is useless if the importer drops its model.
        let url=Bundle.main.url(forResource:"Standard",withExtension:"json",subdirectory:"PricingAssets")!
        let reviewedBook=try JSONSerialization.jsonObject(with:Data(contentsOf:url)) as! Object
        for (id,entry) in reviewedBook["rates"] as! [String:Object] {
            for name in ["fast","flex","ultrafast"] where entry[name] != nil {
                let result=try cost(id,name,1000,100,0,0)
                precondition(result.missingModel==0 && result.priced==1,"Unusable tier for \(id) \(name)")
            }
        }
        precondition(unpublished.unlistedSpeed==1 && unpublished.equivalent==3.047)
        // Compare with CodeBurn's gemini/<id> rows. Bare Vertex rows can
        // carry different priority multipliers or omit Flex entirely.
        let google=try cost("gemini-2.5-flash","fast",14000,100,0,1000)
        let googleFlex=try cost("gemini-3.1-pro-preview-customtools","flex",199001,100,0,1000)
        precondition(google.equivalent==0.008064 && googleFlex.equivalent==0.399302)
        let mixed=try cost("claude-opus-4-6","fast",10000,100,1000,1000,700)
        let premium=try cost("claude-opus-5","fast",10000,100,1000,1000,700)
        precondition(premium.fastCount==1 && premium.hourTokens==700 && premium.equivalent==0.12375)
        let invalid=try cost("claude-opus-4-6","standard",10000,100,1000,1000,1001)
        let assumed=try cost("claude-opus-4-6","standard",10000,100,1000,1000)
        precondition(mixed.hourTokens==700 && mixed.equivalent==0.061875 && mixed.unlistedSpeed==1)
        precondition(invalid.missingDetail==1 && invalid.equivalent==nil)
        precondition(assumed.assumedShortTokens==1000 && assumed.equivalent==0.05925)
        precondition(estimate.unknownSpeed==1 && estimate.hourTokens==0)
        print("PASS CodeBurn Fast, long context, Flex, Ultrafast, mixed cache writes, unknown speed and unpublished tier")
        let noGuess=try event("gpt-6.3-astra-not-a-model",total:272_100,read:0)
        var index=CostContext(table:standard,incomplete:false)
        let repeated=Array(repeating:base,count:64)+[noGuess]
        try index.prepare(repeated)
        let checked=index.value(repeated)!.summary
        precondition(checked.priced==64 && checked.unpriced==1 && checked.knownEquivalent==standard.value(repeated).knownEquivalent)
        let noWritePrice=try event("gpt-5",total:10,read:0,written:1)
        let combined=standard.value([base,noGuess])
        precondition(combined.coverage==0.5 && combined.coverageLabel=="50%" && combined.missingModel==1)
        precondition(combined.equivalent==nil && combined.knownEquivalent==estimate.knownEquivalent)
        precondition(standard.value([noWritePrice]).missingRate==1)
        let alias=try event("claude-opus-4.6",total:100,read:0)
        precondition(standard.value([alias]).priced==1)
        let custom=try parse(#"{"currency":"USD","rates":[{"model":"gpt-6.3-astra","since":"2025-03-01","input":0}]}"#)
        let merged=LocalPricing.effective(custom:custom.data)!
        let freeCall=try event(astra,total:100,read:0)
        let before=try event(astra,at:"2025-02-28T23:59:59Z",total:100,read:0)
        precondition(merged.estimate(freeCall.row,speed:"fast",oneHour:nil).equivalent==0)
        precondition(merged.value([freeCall]).equivalent==0 && merged.value([base]).priced==0)
        precondition(merged.value([before]).standardCount==1 && merged.value([alias]).priced==1)
        precondition(merged.data==custom.data && custom.value([alias]).priced==0)
        let nextCall=try event(astra,at:"2025-03-01T00:00:01Z",total:100,read:0)
        try checkUpdates(before:before,now:freeCall,later:nextCall,mixed:base,longer:longer,custom:custom)
        let context=CostContext(table:merged,incomplete:false)
        var ranked=[RankGroup]()
        for (name,row) in [("unknown",noGuess),("free",freeCall),("priced",alias)] {
            var group=RankGroup(id:name)
            group.totals.add(row.row,amount:row.row.total,pricing:context)
            ranked.append(group)
        }
        let ordered=UsageOrder.cost.sorted(ranked,baseline:[:],totals:\.totals,latest:\.latest)
        precondition(ordered.map(\.id)==["priced","free","unknown"])
        let cached=try event(astra,total:100,read:100)
        var bin=PlotBin(interval:cached.row.date..<cached.row.date.addingTimeInterval(60),title:"",label:"",dayIndex:0,hour:0)
        bin.amount.add(cached.amount(net:true))
        let offline=CostContext(table:standard,incomplete:false)
        offline.add(noGuess.row,to:&bin.cost)
        precondition(bin.barHeight(scale:1,costs:true)==0)
        offline.add(cached.row,to:&bin.cost)
        precondition(bin.barHeight(scale:1)==0 && bin.barHeight(scale:1,costs:true)>0 && bin.cost!.inlinePrice.hasSuffix("*"))
        let cny=try parse(#"{"currency":"CNY","rates":[{"model":"demo","since":"2025-01-01","input":1}]}"#)
        precondition(LocalPricing.effective(custom:cny.data)?.value([base]).priced==0)
        precondition(LocalPricing.effective(custom:Data("broken".utf8))==nil)
        print("PASS bundled rates, cache buckets, strict 272k tier, exact aliases, coverage, custom precedence and currency isolation")
        let table = #"""
        {"currency":"USD","aliases":{"gpt-5":"demo"},"rates":[
          {"model":"demo","since":"2025-01-01","input":10,"cacheRead":1,"cacheWrite":12.5,"output":40,"note":"PRIVATE"},
          {"model":"demo","since":"2025-03-01","until":"2025-04-01","above":200000,"input":12,"discount":0.25,"cacheRead":1},
          {"model":"free","since":"2025-01-01","input":0}],
          "plans":[{"id":"PRIVATE"}],"bills":[{"id":"PRIVATE"}],"token":"PRIVATE","sameCharges":[]}
        """#
        let book=try parse(table)
        precondition(book.currency=="USD" && book.rateCount==3)
        let saved=String(decoding:book.data,as:UTF8.self)
        precondition(!saved.contains("PRIVATE") && !saved.contains("bills") && !saved.contains("plans") && !saved.contains("sameCharges"))
        let reloaded=try LocalPricing(data:book.data)
        let old=try event(at:"2025-02-28T23:59:59Z")
        let newer=try event(total:300_000,read:0)
        let boundary=try event(total:200_000,read:0)
        let end=try event(at:"2025-04-01T00:00:00Z")
        precondition(reloaded.value([old]).equivalent==1.9)
        precondition(reloaded.value([newer]).equivalent==2.7)
        precondition(reloaded.value([boundary]).equivalent==2)
        precondition(reloaded.value([end]).equivalent==1.9)
        let mix=try event(at:"2025-04-01T00:00:01Z",total:10,read:2,written:3,output:4)
        precondition(book.value([mix]).equivalent==0.0002095)
        precondition(book.value([]).equivalent==nil)
        let archived=try event(total:300_000,read:0,archiveTime:true)
        let range=try JSONDecoder().decode(CounterRange.self,from:
            Data(#"{"before":0,"after":300000,"cached":0,"written":0,"output":0}"#.utf8))
        let cumulative=try event(total:300_000,read:0,cumulative:range)
        let both=try event(total:300_000,read:0,archiveTime:true,cumulative:range)
        let mixedTime=book.value([newer,archived,cumulative,both])
        precondition(mixedTime.missingTime==2 && mixedTime.missingCall==1)
        precondition(mixedTime.unpriced==3 && mixedTime.priced==1)
        precondition(mixedTime.equivalent==nil && mixedTime.knownEquivalent==2.7)
        print("PASS archive page timestamps and cumulative totals are excluded once, retaining measured calls")
        print("PASS native book, sanitized round trip, exclusive cache buckets, UTC dates, tiers and discounts")

        let noDetail=try event(written:nil)
        let unknown=try event(nil)
        let selected=try event("grok-4.7",tool:.grokBuild)
        let cacheWrite=try event("grok-4.7",total:120,read:40,written:9,output:20,tool:.grokBuild)
        precondition(standard.value([cacheWrite]).missingRate==1)
        let customGrok=try LocalPricing.adding(to:nil,currency:"USD",model:"grok-4.7",since:"2025-01-01",
                                               input:2,cacheRead:0.5,cacheWrite:3,output:6)
        precondition(customGrok.value([cacheWrite]).equivalent==0.000269)
        let unpriced=try event("gpt-5-mini")
        let tooEarly=try event(at:"2024-12-31T23:59:59Z")
        let missingOutputPrice=try event(total:300_001,read:0,output:1)
        let partial=book.value([old,noDetail,unknown,selected,unpriced,tooEarly,missingOutputPrice])
        precondition(partial.equivalent==nil && partial.knownEquivalent==1.9)
        precondition(partial.priced==1 && partial.unpriced==6)
        precondition(partial.missingModel==1 && partial.missingRate==4 && partial.missingDetail==1)
        let free=try parse(#"{"currency":"USD","rates":[{"model":"gpt-5","since":"2025-01-01","input":0}]}"#)
        precondition(free.value([newer]).equivalent==0 && free.value([old]).equivalent==nil)
        let tiny=try parse(#"{"currency":"USD","rates":[{"model":"gpt-5","since":"2025-01-01","input":0.000000001}]}"#)
        precondition((tiny.value([newer]).equivalent ?? 0)>0)
        print("PASS missing coverage, Grok without a matching rate, unknown prices and explicit zero rates")

        let rate = #"{"model":"gpt-5","since":"2025-01-01","input":10}"#
        let duplicate = #"{"model":"gpt-5","since":"2025-01-01","above":null,"input":20}"#
        reject(#"{"currency":"USD","rates":[\#(rate),\#(duplicate)]}"#)
        reject(#"{"currency":"USD","rates":[\#(rate)],"sameCharges":[{"id":"PRIVATE"}]}"#)
        reject(#"{"currency":"USD","rates":[]}"#)
        reject(#"{"currency":"USD","rates":[\#(rate)],"aliases":{"PRIVATE prompt":"demo"}}"#)
        // An alias must not silently hide the model's own explicit price.
        let shadow=#"{"currency":"USD","aliases":{"gpt-5":"free"},"rates":[\#(rate),{"model":"free","since":"2025-01-01","input":0}]}"#
        reject(shadow)
        precondition(SavedRates(Data(shadow.utf8)).needsRecovery && LocalPricing.effective(custom:Data(shadow.utf8))==nil)
        let identity=try parse(#"{"currency":"USD","aliases":{"gpt-5":"gpt-5"},"rates":[\#(rate)]}"#)
        precondition(identity.value([newer]).equivalent==3)
        for (source,replacement) in [("2025-03-01","2025-02-29"),("2025-04-01","2025-03-01"),
                                     ("0.25","1.5"),("0.25","-1"),("200000","1.2"),("200000","-1"),
                                     ("12.5","-5"),("12.5","true"),("USD","usd"),("demo","/PRIVATE/file"),
                                     ("demo","PRIVATE\nvalue"),("demo",String(repeating:"a",count:129))] {
            reject(table.replacingOccurrences(of:source,with:replacement))
        }
        reject(table+String(repeating:" ",count:LocalPricing.maxBytes))
        let excessive=(0...4096).map { rate.replacingOccurrences(of:"gpt-5",with:"m"+String($0)) }.joined(separator:",")
        reject(#"{"currency":"USD","rates":[\#(excessive)]}"#)
        reject(#"{"currency":"USD","rates":[{"model":"demo","currency":"EUR","since":"2025-01-01","input":1}]}"#)
        print("PASS invalid dates, duplicate tiers, malformed or oversized input, currency and receipt guards")

        precondition(LocalPricing.canonicalModel("gpt-5",in:book)=="demo")
        precondition(LocalPricing.canonicalModel("gpt-5",in:nil)=="gpt-5")
        precondition(LocalPricing.canonicalModel("Gemini 3.1 Pro (High)",in:nil)=="Gemini 3.1 Pro (High)")
        for name in ["", "—", "unknown", "AUTO", "所选 · grok-4.7", "/PRIVATE/dir", "sk-PRIVATE"] {
            precondition(LocalPricing.canonicalModel(name,in:book)==nil)
        }
        let manual=try LocalPricing.adding(to:nil,currency:"USD",model:"gpt-5",since:"2025-02-28",
                                           input:10,cacheRead:1,cacheWrite:12.5,output:40)
        precondition(manual.rateCount==1 && manual.value([old]).equivalent==1.9)
        precondition(manual.value([mix]).equivalent==0.0002095)
        let added=try LocalPricing.adding(to:book,currency:"USD",model:"gpt-5",since:"2025-04-01",
                                         input:0,cacheRead:2,cacheWrite:nil,output:nil)
        let restored=try LocalPricing(data:added.data)
        precondition(restored.rateCount==4 && restored.value([old]).equivalent==1.9)
        precondition(restored.value([newer]).equivalent==2.7 && restored.value([end]).equivalent==1.8)
        precondition(restored.value([mix]).equivalent==nil && book.value([end]).equivalent==1.9)
        func badAddition(_ reason:String,amount:Double?=1,currency:String="USD",
                         model:String="gpt-5",since:String="2025-04-01") {
            do {
                _=try LocalPricing.adding(to:book,currency:currency,model:model,since:since,
                                          input:amount,cacheRead:nil,cacheWrite:nil,output:nil)
                preconditionFailure("Invalid manual rate accepted")
            } catch {precondition(error.localizedDescription.contains(reason))}
        }
        badAddition("已有",since:"2025-01-01")
        badAddition("已有",model:"demo",since:"2025-03-01")
        badAddition("日期",since:"2025-02-29")
        badAddition("模型",model:"所选 · grok-4.7")
        badAddition("币种",currency:"EUR")
        badAddition("至少",amount:nil)
        for amount in [-1.0, Double.nan, Double.infinity, 1e25] {badAddition("单价",amount:amount)}
        print("PASS manual rate creation, alias resolution, preserved tiers and rejected conflicting edits")

        let lines=restored.lines
        precondition(lines.map(\.id)==[0,1,2,3] && lines.map(\.model)==["demo","demo","free","demo"])
        precondition(lines[1].since=="2025-03-01" && lines[1].until=="2025-04-01")
        precondition(lines[1].above==200_000 && lines[1].discount==0.25)
        precondition(lines[0].input==10 && lines[0].cacheRead==1 && lines[0].cacheWrite==12.5 && lines[0].output==40)
        let undo=try restored.removing(3)
        precondition(undo?.data==book.data)
        let noBase=try restored.removing(0)!
        precondition(noBase.lines.map(\.id)==[0,1,2] && noBase.value([old]).equivalent==nil)
        precondition(noBase.value([newer]).equivalent==2.7 && noBase.value([end]).equivalent==1.8)
        let orphan=try noBase.removing(0)!.removing(1)!
        precondition(LocalPricing.canonicalModel("gpt-5",in:orphan)=="demo")
        // Removing the last custom entry for a model keeps intentional aliases.
        // They must still be visible and independently removable after reopening.
        let inputOnly=try event(read:0)
        precondition(!book.leavesAliases(removing:0) && book.aliasesWithoutRates.isEmpty)
        let last=try book.removing(1)!
        precondition(last.leavesAliases(removing:0) && !last.leavesAliases(removing:1))
        precondition(LocalPricing.effective(custom:last.data)?.value([inputOnly]).equivalent==10)
        let reopened=try LocalPricing(data:orphan.data)
        let retained=LocalPricing.Alias(name:"gpt-5",model:"demo")
        precondition(reopened.aliasesWithoutRates==[retained] && !reopened.leavesAliases(removing:0))
        let unpricedAlias=LocalPricing.effective(custom:reopened.data)!.value([inputOnly])
        precondition(unpricedAlias.equivalent==nil && unpricedAlias.missingRate==1)
        let unlinked=try reopened.unlinking(retained)
        let afterSave=try LocalPricing(data:unlinked.data)
        precondition(afterSave.aliasesWithoutRates.isEmpty && afterSave.lines.map(\.model)==["free"])
        precondition(LocalPricing.effective(custom:afterSave.data)?.value([inputOnly]).equivalent==1.25)
        precondition(reopened.names(for:"demo")==["gpt-5"])
        do { _=try last.unlinking(retained);preconditionFailure("Alias now has a custom rate") } catch {}
        let imported=try parse(#"{"currency":"USD","aliases":{"gpt-5-mini":"gpt-5","gpt-5":"demo","other":"demo"},"rates":[{"model":"free","since":"2025-01-01","input":0}]}"#)
        let kept=try imported.unlinking(retained)
        precondition(kept.names(for:"demo")==["other"] && kept.names(for:"gpt-5")==["gpt-5-mini"])
        // A real model label survives ingestion. Its own price differs from the mapped price.
        let referenced=try event("gpt-5-mini",read:0)
        precondition(referenced.row.model=="gpt-5-mini" && standard.value([referenced]).equivalent==0.25)
        precondition(LocalPricing.effective(custom:kept.data)?.value([referenced]).equivalent==1.25)
        print("PASS visible retained aliases, explicit unlink, reference price recovery and unrelated bindings")
        let cleared=try orphan.removing(0)
        precondition(cleared==nil)
        for id in [-1,restored.rateCount] {
            do { _=try restored.removing(id); preconditionFailure("Invalid row removed") }
            catch {precondition(error.localizedDescription.contains("重新选择"))}
        }
        let corrected=try restored.correcting(1,input:6,read:3,write:nil,output:50).binding(["gpt-5","sample-alias"],to:"demo")
        precondition(corrected.lines[1].above==200_000 && corrected.lines[1].discount==0.25 && corrected.lines[1].until=="2025-04-01")
        precondition(LocalPricing.canonicalModel("sample-alias",in:corrected)=="demo")
        precondition(corrected.lines[1].input==6 && restored.lines[1].input != 6)
        do {_=try corrected.binding(["free"],to:"demo");preconditionFailure("Alias masks explicit rate")} catch {}
        print("PASS rate display fields, stable source order, single deletion, retained aliases and empty book")
        try checkPriceSources()
        try await checkScheduler()

    }

    @MainActor static func checkGrokSelections(_ standard:LocalPricing) throws {
        let root=Sample.fixtureRoot.appendingPathComponent("grok-pricing-"+UUID().uuidString)
        let home=root.appendingPathComponent("home"),storage=root.appendingPathComponent("db")
        let file=home.appendingPathComponent(".grok/agent-host-daemon/daemon.log")
        let fm=FileManager.default
        try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        defer {try? fm.removeItem(at:root)}
        let added=["grok-4.3","grok-4.5","grok-4.6","grok-build-0.1"]
        let known=added+["grok-4.7","grok-code-fast-1"]
        let unknown=["auto","default","grok-4.3-unlisted","PRIVATE"]
        func write(_ names:[String]) throws {
            let lines=names.enumerated().map { i,name in
                #"2025-12-22T22:05:0\#(i).310Z DEBUG Setting token details for client token ring meta={module_channel: "stable", loop: "local_loop", action: "userMessageAction", modelName: "\#(name)", usedTokens: 120, maxTokens: 256000, inputTokens: 100, outputTokens: 20, cacheReadTokens: 40, cacheWriteTokens: 0}"#
            }
            try Data((lines.joined(separator:"\n")+"\n").utf8).write(to:file,options:.atomic)
        }
        // Recreate an older ledger with no label, then rescan the same
        // measurements. The editor identifies an event by timestamp.
        try write(Array(repeating:"default",count:added.count))
        let before=try Reader(.grokBuild,home:home,storage:storage).read().reading
        precondition(before.events==added.count && before.rows.allSatisfy{$0.model=="—"})
        try write(known+unknown)
        let reader=Reader(.grokBuild,home:home,storage:storage)
        let previous=try reader.restore(now:Date())
        precondition(previous.events==added.count && previous.rows.allSatisfy{$0.model=="—"})
        let current=try reader.read(force:true).reading
        let reopened=try Reader(.grokBuild,home:home,storage:storage).restore(now:Date())
        for result in [current,reopened] {
            let rows=result.rows.sorted{$0.date<$1.date}
            precondition(result.conflicts==0 && result.total==120*(known.count+unknown.count))
            precondition(Set(rows.prefix(added.count).map(\.id))==Set(before.rows.map(\.id)))
            let expected=known+Array(repeating:"—",count:unknown.count)
            precondition(rows.map(\.model)==expected,"Unexpected Grok editor selections: \(rows.map(\.model))")
        }
        let grok=clients.firstIndex(of:Provider.grokBuild.rawValue)!
        var events=current.rows.sorted{$0.date<$1.date}.map{Event(row:$0,client:grok,day:0,minute:0)}
        let estimate=standard.value(events)
        precondition(estimate.missingModel==unknown.count && estimate.priced==known.count && estimate.equivalent==nil)
        // 60 fresh input, 40 cached input and 20 output tokens, in millionths of USD.
        let microUSD=["grok-4.3":133.0,"grok-4.5":252,"grok-4.6":260,"grok-4.7":260,
                      "grok-build-0.1":108,"grok-code-fast-1":108]
        precondition(Set(known)==Set(microUSD.keys))
        for event in events.prefix(known.count) {
            let expected=microUSD[event.model]!
            let amount=standard.value([event])
            precondition(abs((amount.equivalent ?? -1)*1_000_000-expected)<1e-7,"Wrong estimate for "+event.model)
        }
        // The same model name groups together across tools. Export retains its source.
        let message=Data(#"{"id":"m1","sessionID":"fixture","role":"assistant","modelID":"grok-4.3","time":{"created":1766441150},"tokens":{"input":100,"output":20,"cache":{"read":0,"write":0}}}"#.utf8)
        var ledger=Ledger()
        try ledger.merge(Importer.parse(message,provider:.opencode),from:.opencode)
        let row=MeasureRow(ledger.previewRows.first!,DisplayNames())
        events.append(Event(row:row,client:clients.firstIndex(of:Provider.opencode.rawValue)!,day:0,minute:0))
        precondition(row.model==added[0] && standard.value(events).priced==known.count+1)
        let model=Model(accounts:AccountCenter(nil,detect:{_ in nil}))
        let sheet=RecordSheet(model:model,event:events[0],pricing:standard)
        precondition(sheet.estimate?.summary.equivalent==0.000133)
        model.privacy=true
        precondition(sheet.estimate==nil)
        model.privacy=false
        model.priceUpdates.setEnabled(false)
        precondition(sheet.estimate==nil)
        model.priceUpdates.setEnabled(true)
        precondition(sheet.estimate?.summary.equivalent==0.000133)
        let data=try ActivityExport(events:events,name:{_ in "Sample"}).data(.report)
        let records=try JSONSerialization.jsonObject(with:data) as! [Object]
        precondition(records.count==events.count && records.last?["model_source"] as? String=="logged")
        for (i,name) in known.enumerated() {
            precondition(records[i]["model"] as? String==name && records[i]["model_source"] as? String=="selected")
        }
        precondition(records.dropFirst(known.count).dropLast().allSatisfy{$0["model"] is NSNull && $0["model_source"] is NSNull})
        print("PASS six Grok editor rates, plain names, unknown fallback, enrichment, reopening and source export")
    }
    @MainActor static func checkPriceSources() throws {
        let model=Model(accounts:AccountCenter(nil,detect:{_ in nil}))
        // A filter can suppress global privacy invalidation for an unrelated
        // source. The rate editor still offered that source's models.
        model.ui.filter.client=1
        let now=Date(),epoch=model.ui.privacyEpoch
        model.snapshot=try Sample.history(at:now,count:1,tools:[0])
        let original=RateModelSource(model)
        model.snapshot=try Sample.history(at:now,count:2,tools:[0,1])
        precondition(original.canEdit(model) && original != RateModelSource(model))
        let both=RateModelSource(model)
        let loaded=PriceSettings.LoadKey(model)
        model.snapshot=try Sample.history(at:now,count:3,tools:[0,1])
        precondition(both.canEdit(model) && both==RateModelSource(model))
        precondition(loaded != PriceSettings.LoadKey(model),"New usage did not invalidate the missing-rate list")
        model.snapshot=try Sample.history(at:now,count:1,tools:[1])
        precondition(model.ui.privacyEpoch==epoch && !both.canEdit(model) && both != RateModelSource(model))
        print("PASS a dashboard filter cannot keep retired rate suggestions active")

        let noon=calendar.startOfDay(for:now).addingTimeInterval(12*3600)
        let grok=clients.firstIndex(of:Provider.grokBuild.rawValue)!
        let sample=try Sample.history(at:noon,count:1,tools:[grok],modelName:"grok-4.7")
        let table=LocalPricing.effective(custom:nil)!
        func missing(at date:Date)throws->[String] {
            model.snapshot=Snapshot(sample.readings,now:date,previous:model.snapshot)
            return try RecentPriceModels(snapshot:model.snapshot,custom:nil,table:table).missing.map(\.id)
        }
        // Same readings, first a future record, then a cache write without
        // a published rate, and finally outside the 30-day list.
        let future=try missing(at:noon.addingTimeInterval(-120))
        let before=PriceSettings.LoadKey(model)
        let visible=try missing(at:noon)
        let current=PriceSettings.LoadKey(model)
        precondition(future.isEmpty && visible==["grok-4.7"] && before != current)
        let idle=try missing(at:noon.addingTimeInterval(120))
        precondition(idle==visible && current==PriceSettings.LoadKey(model),"An idle check rebuilt the list")
        let aged=try missing(at:calendar.date(byAdding:.day,value:30,to:noon)!)
        precondition(aged.isEmpty && current != PriceSettings.LoadKey(model))
        print("PASS price suggestions follow new rows, future eligibility and calendar days, ignoring idle checks")
    }

    // Only the opt-in process mounts windows. Sample.activate targets this
    // fixture PID. Keyboard and mouse events stay inside the fixture window.
    @MainActor static func checkEditor() async throws {
        func pause() async throws {try await Task.sleep(for:.milliseconds(550))}
        func escape(_ window:NSWindow) async throws {
            let event=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                windowNumber:window.windowNumber,context:nil,characters:"\u{1b}",charactersIgnoringModifiers:"\u{1b}",isARepeat:false,keyCode:53)!
            guard window.performKeyEquivalent(with:event) else {throw CocoaError(.validationMissingMandatoryProperty)}
            try await pause()
        }
        func modelField(_ sheet:NSWindow) async throws -> NSTextView {
            guard let root=sheet.contentView else {throw CocoaError(.validationMissingMandatoryProperty)}
            let point=NSPoint(x:165,y:root.bounds.height-84)
            for type:NSEvent.EventType in [.leftMouseDown,.leftMouseUp] {
                let event=NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:sheet.windowNumber,
                    context:nil,eventNumber:1,clickCount:1,pressure:1)!
                sheet.sendEvent(event)
            }
            try await Task.sleep(for:.milliseconds(120))
            guard let field=sheet.firstResponder as? NSTextView else {throw CocoaError(.validationMissingMandatoryProperty)}
            return field
        }
        var failed=[String]()
        for spending in [false,true] {
            let suite="price-editor-"+UUID().uuidString
            let prefs=UserDefaults(suiteName:suite)!
            defer {prefs.removePersistentDomain(forName:suite)}
            let accounts=AccountCenter(nil,detect:{_ in nil},login:{_,_,_ in fatalError()},fetch:{_,_ in fatalError()})
            defer {accounts.stop()}
            let model=Model(preferences:prefs,accounts:accounts)
            let now=Date()
            model.snapshot=try Sample.history(at:now,count:1,tools:[0],modelName:"old-model")
            let epoch=model.ui.privacyEpoch
            var closed=false
            let action=spending ? "spending.rates":"prices.rates"
            let view=spending ? AnyView(SpendingView(model:model,subscriptions:SubscriptionBook(prefs)).padding(20)):
                AnyView(PriceSettings(model:model,close:{closed=true}))
            let size=spending ? NSSize(width:700,height:580):NSSize(width:590,height:510)
            let host=NSHostingView(rootView:view)
            host.sizingOptions=[]
            let window=NSWindow(contentRect:NSRect(origin:.zero,size:size),styleMask:.titled,backing:.buffered,defer:false)
            window.isReleasedWhenClosed=false
            window.contentView=host
            window.setContentSize(size)
            window.orderBack(nil)
            defer {window.orderOut(nil)}
            try await pause()
            try await Sample.activate(action)
            guard let first=window.attachedSheet else {throw CocoaError(.validationMissingMandatoryProperty)}
            let field=try await modelField(first)
            precondition(field.string=="old-model",action+" did not offer the original model")
            field.insertText("draft-name",replacementRange:NSRange(location:0,length:field.string.utf16.count))
            model.snapshot=try Sample.history(at:now,count:2,tools:[0],modelName:"old-model")
            try await pause()
            precondition(model.ui.privacyEpoch==epoch && window.attachedSheet===first && field.string=="draft-name")
            if !spending {
                model.snapshot=try Sample.history(at:now,count:2,tools:[0],modelName:"updated-model")
                try await pause()
                precondition(window.attachedSheet===first && field.string=="draft-name")
                try await escape(first)
                try await Sample.activate(action)
                guard let reopened=window.attachedSheet else {throw CocoaError(.validationMissingMandatoryProperty)}
                let revised=try await modelField(reopened)
                precondition(revised.string=="updated-model","Reopened price editor still uses the previous model list")
                revised.insertText("draft-name",replacementRange:NSRange(location:0,length:revised.string.utf16.count))
            }
            model.snapshot=try Sample.history(at:now,count:1,tools:[1],modelName:"remaining-model")
            precondition(model.ui.privacyEpoch==epoch+1)
            try await pause()
            guard window.attachedSheet==nil,!model.ui.editingSpending,!closed else {
                failed.append(action)
                if let stale=window.attachedSheet {window.endSheet(stale)}
                continue
            }
            precondition(LocalPricing.savedRates(in:prefs)==nil)
            try await Sample.activate(action)
            guard let second=window.attachedSheet else {throw CocoaError(.validationMissingMandatoryProperty)}
            let fresh=try await modelField(second)
            precondition(fresh.string=="remaining-model",action+" still offers retired models")
            try await escape(second)
            precondition(window.attachedSheet==nil && !model.ui.editingSpending)
            if !spending {try await escape(window);precondition(closed)}
        }
        precondition(failed.isEmpty,"Stale or empty price sheets: \(failed)")
        print("PASS price editors keep live drafts, dismiss on source loss, reload models and release Escape")
    }

    @MainActor static func checkScheduler() async throws {
        let suite="api-price-test-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        let accounts=AccountCenter(nil,detect:{_ in nil},login:{_,_,_ in fatalError()},fetch:{_,_ in fatalError()})
        defer {accounts.stop()}
        let model=Model(preferences:prefs,accounts:accounts)
        model.snapshot=try Sample.history(at:Date(),count:1,modelName:"gpt-6.3-astra")
        let updates=model.priceUpdates
        var feed=try fixture()
        feed["gpt-6.3-astra"]!["input_cost_per_token"]=0.000010
        let data=try JSONSerialization.data(withJSONObject:feed)
        func wait() async throws {
            for _ in 0..<300 where updates.busy {try await Task.sleep(for:.milliseconds(10))}
            precondition(!updates.busy)
        }
        updates.fetch={request in
            guard request == .catalog else {preconditionFailure("Unexpected network request")}
            return data
        }
        updates.schedule()
        precondition(!updates.busy && updates.checked==nil)
        updates.setAutomatic(true)
        try await wait()
        let checked=updates.checked!
        precondition(updates.changeCount==1 && updates.automatic)
        let reloaded=PriceUpdates(prefs)
        precondition(reloaded.checked==checked && reloaded.changeCount==1 && reloaded.automatic)
        updates.fetch={_ in preconditionFailure("Fresh data should be reused")}
        updates.schedule()
        precondition(!updates.busy)
        let revision=updates.revision
        updates.setAutomatic(false)
        precondition(updates.revision==revision)
        updates.fetch={_ in data}
        updates.refresh()
        try await wait()
        precondition(updates.revision==revision)
        updates.restoreBundled()
        precondition(!updates.automatic && updates.useBundled && updates.source.history.changeCount==0)
        updates.fetch={_ in data}
        updates.refresh()
        try await wait()
        precondition(updates.useBundled && updates.changeCount==1 && updates.source.history.changeCount==0)
        updates.resumeHistory()
        let before=updates.checked
        updates.fetch={_ in Data("{}".utf8)}
        updates.refresh()
        try await wait()
        precondition(updates.checked==before && updates.source.history.changeCount==1)
        updates.fetch={_ in preconditionFailure("Stopped update started network activity")}
        updates.select("CNY")
        updates.refresh()
        model.privacy=true
        try await Task.sleep(for:.milliseconds(20))
        precondition(!updates.busy)
        model.privacy=false
        updates.refresh()
        precondition(updates.busy)
        updates.setEnabled(false)
        precondition(!updates.busy && updates.checked==before)
        print("PASS automatic opt-in, cache reuse, persisted history, offline rollback, manual bundled preference and cancellation")
    }

    typealias Object=[String:Any]
    // Build complete maker rows locally. All additional rows and metadata
    // are unrelated to our signed catalog and must never reach the cache.
    static func fixture()throws->[String:Object] {
        let url=Bundle.main.url(forResource:"Standard",withExtension:"json",subdirectory:"PricingAssets")!
        let data=try Data(contentsOf:url)
        let book=try JSONSerialization.jsonObject(with:data) as! Object
        let aliases=book["aliases"] as! [String:String],rates=book["rates"] as! [String:Object]
        var feed=[String:Object]()
        for i in 0..<1000 {feed["PRIVATE-\(i)"]=[:]}
        for (key,id) in aliases where key.contains("/") {
            let vendor=String(key.split(separator:"/")[0])
            var entry:Object=["litellm_provider":vendor,"mode":"chat","note":"PRIVATE"]
            func add(_ p:Object,_ suffix:String) {
                for (field,slot) in [("input","input_cost_per_token"),("output","output_cost_per_token"),
                                     ("cacheRead","cache_read_input_token_cost"),("cacheWrite","cache_creation_input_token_cost")] {
                    if let amount=p[field] as? Double {entry[slot+suffix]=amount/1_000_000}
                }
            }
            let p=rates[id]!
            add(p,"")
            if let high=p["long"] as? Object,let above=p["above"] as? Int {
                add(high,"_above_\((above+1)/1000)k_tokens")
            }
            feed[vendor=="openai" || vendor=="anthropic" ? id:key]=entry
        }
        return feed
    }

    static func checkUpdates(before:Event,now:Event,later:Event,mixed:Event,longer:Event,custom:LocalPricing)throws {
        let stamp=now.row.date,model="gpt-6.3-astra",input="input_cost_per_token"
        let base=try fixture()
        func encode(_ feed:[String:Object])throws->Data {try JSONSerialization.data(withJSONObject:feed)}
        var history=PriceHistory()
        let original=try encode(base)
        try history.update(original,at:stamp.addingTimeInterval(-1))
        precondition(history.valid && history.changeCount==0)
        var feed=base
        feed[model]![input]=0.00001
        feed[model]!["cache_creation_input_token_cost_above_12hr_above_272k_tokens"]=0.00004
        feed["openrouter/openai/"+model]=[input:0.0009]
        try history.update(encode(feed),at:stamp)
        precondition(history.valid && history.changeCount==1 && history.checked==stamp)
        feed[model]=nil
        try history.update(encode(feed),at:stamp.addingTimeInterval(0.5))
        precondition(history.changeCount==1)
        let retained=LocalPricing.effective(custom:nil,history:history)!
        precondition(retained.value([later]).equivalent==0.001)
        try history.update(original,at:later.row.date)
        let bytes=try JSONEncoder().encode(history)
        precondition(!String(decoding:bytes,as:UTF8.self).contains("PRIVATE"))
        let persisted=try JSONDecoder().decode(PriceHistory.self,from:bytes)
        precondition(persisted.valid && persisted.changeCount==2)
        let book=LocalPricing.effective(custom:nil,history:persisted)!
        precondition(book.value([before]).equivalent==0.0008 && book.value([now]).equivalent==0.001)
        precondition(book.value([later]).equivalent==0.0008 && book.value([longer]).equivalent==1.326016)
        let sum=book.value([before,now,later])
        precondition(sum.standardCount==3 && sum.onlineCount==2 && sum.referenceDate==LocalPricing.bundledDate)

        let fx=FXQuote(code:"CNY",rate:7,date:"2025-03-01")
        let converted=LocalPricing.effective(custom:nil,history:persisted,fx:fx)!
        let x=converted.value([mixed])
        precondition(converted.currency=="CNY" && x.fx==fx && x.equivalent==5.628)
        precondition(abs(x.input-4.9)<1e-10 && abs(x.cacheRead-0.56)<1e-10 &&
                     abs(x.output-0.028)<1e-10 && abs(x.cacheWrite-0.14)<1e-10)
        let free=LocalPricing.effective(custom:custom.data,history:persisted,fx:fx)!
        precondition(free.value([now]).equivalent==0 && free.value([mixed]).priced==0)
        let manual=try LocalPricing.adding(to:nil,currency:"USD",model:model,since:"2025-03-01",
                                           input:3,cacheRead:nil,cacheWrite:nil,output:nil)
        let local=LocalPricing.effective(custom:manual.data,history:persisted,fx:fx)!
        precondition(local.value([now]).equivalent==0.0021 && local.value([now]).standardCount==0)
        precondition(manual.value([now]).equivalent==0.0003 && local.data==manual.data)
        let euros=try LocalPricing.adding(to:nil,currency:"EUR",model:model,since:"2025-03-01",
                                         input:3,cacheRead:nil,cacheWrite:nil,output:nil)
        let separate=LocalPricing.effective(custom:euros.data,history:persisted,fx:fx)!
        precondition(separate.currency=="EUR" && separate.value([now]).equivalent==0.0003 && separate.value([now]).fx==nil)
        print("PASS first-observed pricing history, exact replay, retention, custom rates, FX buckets and currency isolation")

        func reject(_ bad:Data,at:Date=Date()) {
            let previous=history.checked
            do {try history.update(bad,at:at);preconditionFailure("Invalid price update accepted")}
            catch {precondition(history.checked==previous && history.changeCount==2 && history.valid)}
        }
        reject(original,at:stamp)
        reject(Data("{}".utf8))
        reject(Data(repeating:32,count:PriceHistory.maxBytes+1))
        reject(try encode(base.filter{$0.key.hasPrefix("PRIVATE")}))
        let invalidFields:[(String,Any?)]=[(input,0), (input,-1), (input,true), (input,0.01),
                                          ("cache_read_input_token_cost",nil), ("litellm_provider","proxy"),
                                          ("input_cost_per_token_above_272k_tokens",nil),
                                          ("input_cost_per_token_above_100k_tokens",0.000016)]
        for (key,value) in invalidFields {
            var invalid=base
            invalid[model]![key]=value
            reject(try encode(invalid))
        }
        var broken=try JSONSerialization.jsonObject(with:bytes) as! Object
        // Simulate a previously installed bundle with a different initial rate.
        var past=broken
        var anchors=past["baseline"] as! [String:Object]
        anchors[model]!["input"]=7
        past["baseline"]=anchors
        let earlier=try JSONDecoder().decode(PriceHistory.self,from:JSONSerialization.data(withJSONObject:past))
        let across=LocalPricing.effective(custom:nil,history:earlier)!
        precondition(earlier.valid && across.value([before]).equivalent==0.0007 && across.value([now]).equivalent==0.001)
        broken["feedCount"]=1
        let corrupt=try JSONDecoder().decode(PriceHistory.self,from:JSONSerialization.data(withJSONObject:broken))
        precondition(!corrupt.valid && LocalPricing.effective(custom:nil,history:corrupt)?.value([now]).equivalent==0.0008)
        print("PASS size, provider, coverage, price spike, rollback, tier and cache-slot guards")
        if let path=ProcessInfo.processInfo.environment["TP_LIVE_FEED"] {
            var live=PriceHistory()
            try live.update(Data(contentsOf:URL(fileURLWithPath:path)),at:Date())
            precondition(live.valid && live.checked != nil)
            print("PASS downloaded LiteLLM feed, observed changes",live.changeCount)
        }
    }
}

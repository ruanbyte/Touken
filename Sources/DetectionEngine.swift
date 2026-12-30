import Foundation
import JavaScriptCore
import CryptoKit
import Compression
import CZstd

struct DetectionReply:Codable,Equatable {
    let text:String
    let expected_count:Int
}
struct DetectionRank:Codable,Equatable {
    let display_name:String
    let probability:Double?
}
struct DetectionReport:Codable,Equatable {
    let decision:String
    let results:[DetectionRank]
    let probability_status:String?
}

enum DetectionError:Error {
    case missing, signature, incompatible, invalid, engine, interrupted
}

// npm registry signatures cover the exact package name, version and integrity.
// The URL and trust anchor are local constants. Never trust a downloaded key,
// tarball URL, lifecycle script or filesystem path from a data package.
struct DetectionRelease:Codable {
    struct Signature:Codable { let keyid:String; let sig:String }
    struct Distribution:Codable { let integrity:String; let signatures:[Signature] }
    let name:String
    let version:String
    let dist:Distribution

    static let baseline="0.0.1798362275455"
    private static let keyID="SHA256:DhQ8wR5APBvFHLF/+Tc+AYvPOdTpcIDqOhxsBHRwC7U"
    private static let key="MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEY6Ya7W++7aUPzvMTrezH6Ycx3c+HOKYCcNGybJZSCJq/fd7Qa8uuAKtdIkUQtQiEKERhAmE5lMMJhP8OkDOa2g=="

    func verify() throws {
        guard name=="lmfpd-data", version.hasPrefix("0.0."),version.utf8.count==17,
              version.dropFirst(4).utf8.allSatisfy({(48...57).contains($0)}),
              version >= Self.baseline, dist.integrity.hasPrefix("sha512-"),
              let der=Data(base64Encoded:Self.key) else {throw DetectionError.incompatible}
        let publicKey=try P256.Signing.PublicKey(derRepresentation:der)
        let message=Data("\(name)@\(version):\(dist.integrity)".utf8)
        for s in dist.signatures where s.keyid==Self.keyID {
            if let bytes=Data(base64Encoded:s.sig),
               let signature=try? P256.Signing.ECDSASignature(derRepresentation:bytes),
               publicKey.isValidSignature(signature,for:message){return}
        }
        throw DetectionError.signature
    }
}

// Retain the signed archive on disk. Extract only in memory, without launching
// tools or materializing tar paths. Reject changes of format until reviewed.
struct DetectionArchive:Codable {
    static let limit=24*1024*1024
    let release:DetectionRelease
    let payload:Data

    private struct Manifest:Decodable {
        struct Model:Decodable {let id:String;let display_name:String}
        struct File:Decodable {let parts:[String];let bytes:Int;let sha256:String}
        let schema:String,detector_schema:String,built_at:String
        let models:[Model]
        let files:[String:File]
    }

    func open() throws -> DetectionBank {
        try release.verify()
        guard payload.count>20,payload.count<=Self.limit,
              release.dist.integrity=="sha512-"+Data(SHA512.hash(data:payload)).base64EncodedString(),
              payload.prefix(4)==Data([0x1f,0x8b,8,0]) else {throw DetectionError.signature}

        // npm's plain gzip header has no options. Both compressed layers have
        // hard limits independent of metadata supplied by the remote server.
        let length=Int(payload.withUnsafeBytes{$0.loadUnaligned(fromByteOffset:payload.count-4,as:UInt32.self)})
        guard (1024...Self.limit).contains(length),length%512==0 else{throw DetectionError.invalid}
        var tar=Data(count:length+1)
        let written=tar.withUnsafeMutableBytes{dst in payload.withUnsafeBytes{src in
            compression_decode_buffer(dst.bindMemory(to:UInt8.self).baseAddress!,dst.count,
                src.bindMemory(to:UInt8.self).baseAddress!.advanced(by:10),src.count-18,nil,COMPRESSION_ZLIB)
        }}
        guard written==length else{throw DetectionError.invalid}
        var files=[String:Data](),offset=0
        while offset+512<=length && tar[offset] != 0 {
            func field(_ start:Int,_ n:Int)->String{
                String(decoding:tar[(offset+start)..<(offset+start+n)].prefix(while:{$0 != 0}),as:UTF8.self)
            }
            let path=field(0,100)
            guard tar[offset+156]==48,files.count<32,files[path]==nil,
                  let size=Int(field(124,12).trimmingCharacters(in:.whitespaces),radix:8),size>0,size<=length-offset-512 else{throw DetectionError.invalid}
            offset+=512
            files[path]=tar.subdata(in:offset..<offset+size)
            offset+=((size+511)/512)*512
        }
        guard let manifest=files["package/bundle.json"],manifest.count<=512*1024,
              let license=files["package/LICENSE"],
              license == (try DetectionEngine.resource("Dubias-LICENSE.txt")) else{throw DetectionError.incompatible}
        let bank=try JSONDecoder().decode(Manifest.self,from:manifest)
        guard bank.schema=="lmfpd-data-v1",bank.detector_schema=="shared-detector-v2",
              (3...512).contains(bank.models.count),
              Set(bank.models.map(\.id)).count==bank.models.count,
              bank.models.allSatisfy({!$0.display_name.isEmpty && $0.display_name.utf8.count<=200}),
              let item=bank.files["shared_detector.bin"],item.bytes>0,item.bytes<=Self.limit,
              !item.parts.isEmpty,Set(item.parts).count==item.parts.count,
              files.count==item.parts.count+3,files["package/package.json"] != nil else{throw DetectionError.incompatible}
        var packed=Data()
        for part in item.parts {
            guard part.hasPrefix("shared_detector.bin."),part.hasSuffix(".zst"),
                  let data=files["package/chunks/"+part] else{throw DetectionError.invalid}
            packed.append(data)
        }
        guard packed.count==item.bytes else{throw DetectionError.invalid}
        return DetectionBank(version:release.version,manifest:manifest,packed:packed,digest:item.sha256,
                             count:bank.models.count,built:bank.built_at)
    }
}

struct DetectionBank {
    let version:String
    let manifest:Data
    let packed:Data
    let digest:String
    let count:Int
    let built:String

    func unpack() throws -> Data {
        let size=packed.withUnsafeBytes{ZSTD_getFrameContentSize($0.baseAddress,$0.count)}
        guard size>=8,size<=64*1024*1024 else{throw DetectionError.invalid}
        var data=Data(count:Int(size))
        let n=data.withUnsafeMutableBytes{dst in packed.withUnsafeBytes{src in
            ZSTD_decompress(dst.baseAddress,dst.count,src.baseAddress,src.count)
        }}
        guard n==data.count,SHA256.hash(data:data).map({String(format:"%02x",$0)}).joined()==digest
        else {throw DetectionError.invalid}
        return data
    }
}

enum DetectionEngine {
    static func resource(_ name:String)throws -> Data {
        guard let root=Bundle.main.resourceURL else{throw DetectionError.missing}
        return try Data(contentsOf:root.appendingPathComponent("DetectionAssets").appendingPathComponent(name))
    }

    static func exampleReport(_ count:Int)->DetectionReport {
        if (1...3).contains(count),
           let reports=try? JSONDecoder().decode([DetectionReport].self,from:resource("example-reports.json")),
           reports.count==3{return reports[count-1]}
        return DetectionReport(decision:"unavailable",results:[],probability_status:nil)
    }

    // Workers take a snapshot. Replacing the current library cannot mix a bank
    // and a detector from different versions within a score.
    private static let lock=NSLock()
    private static var active:DetectionBank?
    static func activate(_ bank:DetectionBank?){lock.withLock{active=bank}}

    static func analyze(_ replies:[DetectionReply]) throws -> DetectionReport {
        guard let bank=lock.withLock({active}) else{throw DetectionError.missing}
        return try analyze(replies,bank:bank)
    }

    static func validate(_ bank:DetectionBank) throws {
        let samples=try JSONDecoder().decode([[DetectionReply]].self,from:resource("examples.json"))
        guard let triple=samples.first,triple.count==3 else{throw DetectionError.missing}
        let report=try analyze(triple,bank:bank)
        guard report.decision=="scored",report.results.count>=3,
              report.results.first?.display_name=="claude-haiku-4.5" else{throw DetectionError.incompatible}
    }

    private static func analyze(_ replies:[DetectionReply],bank:DetectionBank)throws -> DetectionReport {
        guard (1...3).contains(replies.count),
              replies.allSatisfy({(1...1024).contains($0.expected_count) && $0.text.utf8.count<=32000}),
              let ctx=JSContext(),
              let wasm=Data(base64Encoded:try resource("rerank.b64")) else{throw DetectionError.engine}
        func attach(_ data:Data,_ key:String)throws {
            guard let arr=JSObjectMakeTypedArray(ctx.jsGlobalContextRef,kJSTypedArrayTypeUint8Array,data.count,nil),
                  let buffer=JSObjectGetTypedArrayBytesPtr(ctx.jsGlobalContextRef,arr,nil) else{throw DetectionError.engine}
            data.copyBytes(to:buffer.assumingMemoryBound(to:UInt8.self),count:data.count)
            ctx.setObject(JSValue(jsValueRef:arr,in:ctx),forKeyedSubscript:key as NSString)
        }
        let raw=try bank.unpack()
        let length=Int(raw.withUnsafeBytes{$0.loadUnaligned(as:UInt32.self)})
        guard (1...1024*1024).contains(length),length+4<raw.count else{throw DetectionError.invalid}
        try attach(raw,"rawData")
        try attach(wasm,"wasmBytes")
        ctx.setObject(String(decoding:raw[4..<4+length],as:UTF8.self),forKeyedSubscript:"headerJSON" as NSString)
        ctx.setObject(String(decoding:bank.manifest,as:UTF8.self),forKeyedSubscript:"manifest" as NSString)
        ctx.setObject(String(decoding:try JSONEncoder().encode(replies),as:UTF8.self),forKeyedSubscript:"answers" as NSString)
        let js=String(decoding:try resource("scoring.js"),as:UTF8.self)
        let result=ctx.evaluateScript(js+"""

        const data=referenceData(JSON.parse(manifest),decodeDetector(rawData));
        JSON.stringify(analyzeOutputs(JSON.parse(answers),data.bank,data.detector,false));
        """)
        guard let result,result.isString,let s=result.toString() else{throw DetectionError.engine}
        return try JSONDecoder().decode(DetectionReport.self,from:Data(s.utf8))
    }
}

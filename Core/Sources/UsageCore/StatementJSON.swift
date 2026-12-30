import Foundation

/// A flat array of statement objects. Read fields before building a dictionary:
/// decoding a whole object could hide duplicate keys and round decimal amounts.
struct StatementJSON {
    private static let fields = StatementCSV.header.split(separator:",").map(String.init)
    private let bytes:[UInt8]
    private let file:Int
    private var offset = 0
    private var item = 0
    private var invalid:StatementBatch.Issue {
        .invalid(.init(file:file,line:item,format:.json))
    }

    static func rows(_ data:Data,file:Int) throws -> [Substring] {
        try Task.checkCancellation()
        guard data.count <= StatementCSV.byteLimit else { throw StatementBatch.Issue.tooLarge }
        var parser = Self(bytes:Array(data),file:file)
        return try parser.array()
    }

    private mutating func array() throws -> [Substring] {
        if bytes.starts(with:[0xef,0xbb,0xbf]) { offset = 3 }
        guard take(0x5b), !take(0x5d) else { throw invalid } // [
        var rows = [Substring]()
        repeat {
            try Task.checkCancellation()
            guard rows.count < StatementCSV.rowLimit else { throw StatementBatch.Issue.tooLarge }
            item = rows.count + 1
            rows.append(try object())
        } while take(0x2c) // ,
        guard take(0x5d) else { throw invalid } // ]
        item = 0
        skipSpace()
        guard offset == bytes.count else { throw invalid }
        return rows
    }

    private mutating func object() throws -> Substring {
        guard take(0x7b) else { throw invalid } // {
        var values = [String:String](minimumCapacity:Self.fields.count)
        repeat {
            let key = try string()
            guard Self.fields.contains(key), values[key] == nil, take(0x3a) else { throw invalid } // :
            skipSpace()
            if key == "amount", offset < bytes.count, bytes[offset] != 0x22 {
                values[key] = try number()
            } else {
                values[key] = try string()
            }
        } while take(0x2c)
        guard take(0x7d) else { throw invalid } // }
        if values["refundOf"] == nil { values["refundOf"] = "" }
        guard values.count == Self.fields.count else { throw invalid }
        // All strings are safe unquoted fields. Reuse the batch's date,
        // amount, identity, duplicate and cross-file refund checks.
        return Self.fields.compactMap { values[$0] }.joined(separator:",")[...]
    }

    private mutating func number() throws -> String {
        let start = offset
        while offset < bytes.count, (48...57).contains(bytes[offset]) || bytes[offset] == 0x2e {
            offset += 1
        }
        let text = String(decoding:bytes[start..<offset],as:UTF8.self)
        guard StatementCSV.amount(text) != nil,
              offset-start <= 1 || bytes[start] != 48 || bytes[start+1] == 0x2e else { throw invalid }
        return text
    }

    private mutating func string() throws -> String {
        guard take(0x22) else { throw invalid }
        let start = offset
        var escaped = false
        while offset < bytes.count, bytes[offset] != 0x22 {
            if bytes[offset] == 0x5c {
                escaped = true
                offset += 1
            }
            offset += 1
        }
        guard offset < bytes.count else { throw invalid }
        let end = offset
        offset += 1
        let result:String
        if escaped {
            let token = Data(bytes[(start-1)..<offset])
            guard let decoded = try? JSONDecoder().decode(String.self,from:token) else { throw invalid }
            result = decoded
        } else {
            result = String(decoding:bytes[start..<end],as:UTF8.self)
        }
        // The statement schema uses ASCII identifiers. Reject delimiters,
        // controls and malformed UTF-8 (including replacement characters).
        guard result.utf8.allSatisfy({ (32...126).contains($0) && $0 != 0x2c && $0 != 0x22 })
        else { throw invalid }
        return result
    }

    private mutating func skipSpace() {
        while offset < bytes.count {
            switch bytes[offset] {
            case 9,10,13,32: offset += 1
            default: return
            }
        }
    }

    private mutating func take(_ byte:UInt8) -> Bool {
        skipSpace()
        guard offset < bytes.count, bytes[offset] == byte else { return false }
        offset += 1
        return true
    }
}

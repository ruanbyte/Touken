import Foundation

/// A local, user-entered label. It never changes the measurement's original
/// account scope, statement matching, subscription estimates or budget.
public struct UsageOwner: Hashable, Codable, Sendable {
    public enum Payer:String, Codable, CaseIterable, Sendable { case personal, company }
    public let account:String
    public let workspace:String
    public let payer:Payer

    public init(account:String,workspace:String,payer:Payer) throws {
        self.account = try Self.label(account)
        self.workspace = try Self.label(workspace)
        self.payer = payer
    }

    private static func label(_ input:String) throws -> String {
        let text = input.trimmingCharacters(in:CharacterSet(charactersIn:" ")).precomposedStringWithCanonicalMapping
        guard (1...24).contains(text.unicodeScalars.count),
              !["未归属","未分配","unassigned","unknown","未知"].contains(text.lowercased()) else {
            throw LocalError.invalid
        }
        var alphanumeric = false
        for c in text.unicodeScalars {
            switch c.properties.generalCategory {
            case .lowercaseLetter, .uppercaseLetter, .titlecaseLetter, .otherLetter, .decimalNumber:
                alphanumeric = true
            default:
                guard c == " " || c == "-" || c == "_" else { throw LocalError.invalid }
            }
        }
        guard alphanumeric else { throw LocalError.invalid }
        return text
    }

    public init(from decoder:Decoder) throws {
        let values = try decoder.container(keyedBy:CodingKeys.self)
        let account = try values.decode(String.self,forKey:.account)
        let workspace = try values.decode(String.self,forKey:.workspace)
        try self.init(account:account,workspace:workspace,payer:values.decode(Payer.self,forKey:.payer))
        guard self.account.utf8.elementsEqual(account.utf8),
              self.workspace.utf8.elementsEqual(workspace.utf8) else { throw LocalError.invalid }
    }
}

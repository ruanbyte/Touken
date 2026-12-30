import Foundation

/// Explicitly retained budgets only. Aliases, transaction IDs, charges, CSV paths,
/// coverage attestations and imported rows never enter this representation.
public struct BudgetPreferences: Equatable, Sendable {
    private struct Rule: Codable, Equatable, Sendable {
        let cents: Int
        let months: [String:UInt8]
        var valid: Bool {
            guard (1...99_999_999_999).contains(cents), months.count <= 24 else { return false }
            return months.allSatisfy { month, flags in
                guard (1...3).contains(flags), month.utf8.count == 7,
                      let year = Int(month.prefix(4)), (1970...2099).contains(year),
                      let m = Int(month.suffix(2)), (1...12).contains(m) else { return false }
                return month == String(format:"%04d-%02d",year,m)
            }
        }
    }
    private struct Contents: Codable, Equatable, Sendable {
        let version: Int
        let salt: UUID
        var rules: [String:Rule]
    }
    private var contents: Contents?
    public init() {}
    public var count: Int { contents?.rules.count ?? 0 }

    // This prevents storing plaintext aliases. It is not encryption, and
    // someone with access to the database could guess short aliases.
    private func key(_ scope: MonthlyBudget.Scope, _ salt: UUID) -> String {
        Ledger.key("personal-api-v1",salt.uuidString,scope.service,scope.account,scope.workspace,scope.currency)
    }
    private func rule(_ scope: MonthlyBudget.Scope) -> Rule? {
        guard let contents else { return nil }
        return contents.rules[key(scope,contents.salt)]
    }
    public subscript(scope: MonthlyBudget.Scope) -> Int? { rule(scope)?.cents }

    public mutating func remember(_ limits: MonthlyBudget.Limits, for scope: MonthlyBudget.Scope) throws {
        guard let cents = limits[scope] else { throw LocalError.invalid }
        var value = contents ?? Contents(version:1,salt:UUID(),rules:[:])
        let id = key(scope,value.salt)
        guard value.rules[id] != nil || count < 128 else { throw LocalError.tooLarge }
        var months = value.rules[id]?.months ?? [:]
        for (k,seen) in limits.delivered where k.scope == scope && !seen.isEmpty {
            if seen.contains(.actual) { months[k.month,default:0] |= 1 }
            if seen.contains(.projected) { months[k.month,default:0] |= 2 }
        }
        for month in months.keys.sorted().dropLast(24) { months[month] = nil }
        let rule = Rule(cents:cents,months:months)
        guard rule.valid else { throw LocalError.invalid }
        value.rules[id] = rule
        contents = value
    }
    public mutating func forget(_ scope: MonthlyBudget.Scope) {
        guard let salt = contents?.salt else { return }
        let id = key(scope,salt)
        contents?.rules[id] = nil
        if count == 0 { contents = nil }
    }
    public func restore(_ scope: MonthlyBudget.Scope, into limits: inout MonthlyBudget.Limits) {
        guard let saved = rule(scope) else { return }
        limits.limits[scope] = saved.cents
        for (month,flags) in saved.months {
            let key = MonthlyBudget.Key(scope:scope,month:month)
            if flags & 1 != 0 { limits.delivered[key,default:[]].insert(.actual) }
            if flags & 2 != 0 { limits.delivered[key,default:[]].insert(.projected) }
        }
    }

    func encoded() throws -> Data {
        guard let contents else { throw LocalError.invalid }
        return try JSONEncoder().encode(contents)
    }
    init(validating data: Data) throws {
        guard data.count <= 128*1024 else { throw LocalError.tooLarge }
        let value = try JSONDecoder().decode(Contents.self,from:data)
        guard value.version == 1, (1...128).contains(value.rules.count),
              value.rules.allSatisfy({ Ledger.keyOK($0.key) && $0.value.valid }) else { throw LocalError.invalid }
        contents = value
    }
}

"""Add a bounded, process-local Codex append proof to the staged UsageCore."""
import sys
from pathlib import Path

engine = Path(sys.argv[1]).resolve(strict=True)
if not engine.name.startswith('engine.') or engine.parent == Path(__file__).resolve().parent:
    raise SystemExit("Expected an isolated staging directory")


def replace(source, key, replacement):
    if source.count(key) != 1:
        raise SystemExit("Expected one ledger anchor for " + key[:65])
    return source.replace(key, replacement)


ledger = engine / 'Ledger.swift'
vault = engine / 'LocalVault.swift'
if any(f.is_symlink() or f.stat().st_nlink != 1 for f in (ledger, vault)):
    raise SystemExit("Expected private ledger sources")
source = ledger.read_text()
source = replace(source, '    var facts: [String:Entry] = [:]', '''    // Copies share only the identity of their immutable fact set. Every
    // mutation (including erase, imports and in-place refinements) severs
    // that identity. Neither counts nor timestamps identify a baseline.
    private final class FactRevision: Sendable {}
    private var factRevision = FactRevision()
    private var codexRange: ClosedRange<Date>?
    private var codexAppend: (base: FactRevision, rows: [Entry])?
    var facts: [String:Entry] = [:] {
        didSet {
            factRevision = FactRevision()
            codexRange = nil
            codexAppend = nil
        }
    }

    func appendedCodexFacts(since old: Ledger) -> [Entry]? {
        guard let proof = codexAppend, proof.base === old.factRevision,
              !old.isWindow, !isWindow, old.facts.count + proof.rows.count == facts.count
        else { return nil }
        return proof.rows
    }''')

source = replace(source, '''        // A late marker can refine an existing response, never create one.
        if provider == .codex {''', '''        // Each input must have produced a distinct new ID. This rules
        // out replay, conflict, enrichment, filtering and withdrawals.
        var appendOnly = provider == .codex && origin == .folder && scope == "—" &&
            !provider.tracksCacheSubtotal && snapshots.isEmpty && report.conflicts.isEmpty &&
            added.count <= 1024 && added.count == report.rows.count &&
            next.count == facts.count + added.count
        // A late marker can refine an existing response, never create one.
        if provider == .codex {''')
source = replace(source, '''                row.attribution = UsageAttribution.merge(prior,claim)
                next[id] = row''', '''                row.attribution = UsageAttribution.merge(prior,claim)
                if !added.contains(id) { appendOnly = false }
                next[id] = row''')

source = replace(source, '''        var missingCache = false
        for row in next.values where row.provider == provider {''', '''        // Read only final rows, after any purpose refinements. Reuse the
        // range computed over these exact facts, never untrusted health
        // metadata restored from disk. First merge after load scans once.
        let base = factRevision
        var inserted: [Entry]?
        if appendOnly {
            let rows = added.compactMap { next[$0] }
            if rows.count == added.count { inserted = rows }
        }
        var missingCache = false
        if let rows = inserted, let bounds = codexRange {
            state.earliest = bounds.lowerBound
            state.latest = bounds.upperBound
            for row in rows {
                difference.insert(row,today:today)
                state.earliest = min(state.earliest ?? row.date,row.date)
                state.latest = max(state.latest ?? row.date,row.date)
            }
        } else {
            for row in next.values where row.provider == provider {''')
# Keep the existing full comparison (including staged pricing) verbatim.
begin = '            for row in next.values where row.provider == provider {\n'
end = '        facts = next\n'
if source.count(begin) != 1 or source.count(end) != 1:
    raise SystemExit('Unexpected full ledger comparison layout')
prefix, tail = source.split(begin)
body, suffix = tail.split(end)
if 'row.pricing != original.pricing' not in body:
    raise SystemExit('Run LedgerDelta after AppendGrowth')
source = prefix + begin + ''.join('    ' + line for line in body.splitlines(keepends=True)) + '''        }
        facts = next
        if provider == .codex, let first = state.earliest, let last = state.latest {
            codexRange = first...last
        }
        if let rows = inserted { codexAppend = (base,rows) }
''' + suffix

storage = vault.read_text()
storage = replace(storage, '''                for key in old.facts.keys where book.facts[key] == nil {
                    try write(.fact,key)
                    removedFacts = true
                }''', '''                // Keep requireCurrent(), the SQLite transaction, non-fact
                // comparisons and the metadata commit on both paths.
                let appended = cleaning ? nil : book.appendedCodexFacts(since: old)
                if appended == nil {
                    for key in old.facts.keys where book.facts[key] == nil {
                        try write(.fact,key)
                        removedFacts = true
                    }
                }''')
storage = replace(storage, '''                for (id, row) in book.facts {
                    if let prior = old.facts[id], prior == row, prior.intakeTiming == row.intakeTiming,
                       prior.cacheRefined == row.cacheRefined, prior.pricing == row.pricing { continue }
                    guard row.valid else { throw LocalError.invalid }
                    try write(.fact, id, encoder.encode(Fact(row)))
                }''', '''                func writeFact(_ id: String, _ row: Entry) throws {
                    guard row.valid else { throw LocalError.invalid }
                    try write(.fact, id, encoder.encode(Fact(row)))
                }
                if let appended {
                    for row in appended { try writeFact(row.id,row) }
                } else {
                    for (id, row) in book.facts {
                        if let prior = old.facts[id], prior == row, prior.intakeTiming == row.intakeTiming,
                           prior.cacheRefined == row.cacheRefined, prior.pricing == row.pricing { continue }
                        try writeFact(id,row)
                    }
                }''')
ledger.write_text(source)
vault.write_text(storage)

// Shared display boundary for the Mac sheet and the loopback dashboard.
// Never forward the ledger, peer identity, event tags or detailed coverage.
const amount = value => Number.isSafeInteger(value) && value >= 0 ? value : null
export function pairDetails(p) {
  const paired = p?.paired === true && !p.unavailable
  const s = paired ? p.summary : null
  return {
    paired, unavailable: p?.unavailable === true,
    role: paired && ['client','server'].includes(p.role) ? p.role : undefined,
    failed: paired && p.connection === 'sync-failed',
    lastSync: paired && typeof p.lastSync === 'string' && Number.isFinite(Date.parse(p.lastSync))
      ? new Date(p.lastSync).toISOString() : null,
    summary: s ? {
      local: amount(s.local?.total), other: amount(s.peer?.total),
      total: amount(s.total), overlap: amount(s.overlap), conflicts: amount(s.conflicts),
      verified: amount(s.verifiedTotal), ...(s.needsResync === true ? {needsResync:true} : {}),
      incomplete: s.coverageIncomplete === true
    } : null
  }
}

"""Limit compacted spawn support to the staged Preview scanner."""
from pathlib import Path
import sys

engine = Path(sys.argv[1]).resolve(strict=True)
scanner = engine / "FolderScanner.swift"
if not engine.name.startswith("engine.") or scanner.is_symlink() or scanner.stat().st_nlink != 1:
    raise SystemExit("Expected a private scanner copy")
s = scanner.read_text()
for marker, replacement in [
    ("series?.count != 0 || series?.invalid == true",
     "series?.count != 0 || series?.invalid == true || (series?.hasCheckpoint == true && files.first?.header?.inheritsContext == false)"),
    ("    var guardian:GuardianProof?", "    var guardian:GuardianProof?\n    var compactSpawn:CompactSpawn?"),
    ("if header.archiveSubagent {cursor.guardian=GuardianProof(line,header:header)}",
     """if header.archiveSubagent {
                            cursor.guardian=GuardianProof(line,header:header)
                            cursor.compactSpawn=CompactSpawn(line,header:header)
                        }"""),
    ("cursor.guardian?.observe(line)", "cursor.guardian?.observe(line)\n                                    cursor.compactSpawn?.observe(line)"),
    ("    private var anchor:CodexRestatement?", """    private var anchor:CodexRestatement?
    var hasCheckpoint:Bool {anchor != nil}"""),
    ("if header.inheritsContext, entries.isEmpty, anchor == nil,",
     "if header.inheritsContext || header.spawnParent != nil, entries.isEmpty, anchor == nil,"),
    ("              header.inheritsContext || entry.point.continues(previous?.point) else",
     """              header.inheritsContext || (previous == nil && anchor != nil
                ? anchor.map { entry.point.continuesAfter($0.counter) } == true
                : entry.point.continues(previous?.point)) else"""),
    ("                  let first = try chain.firstOwned(",
     """                  header.inheritsContext || !chain.hasCheckpoint || reviews.contains(header.id),
                  let first = try chain.firstOwned("""),
]:
    if s.count(marker) != 1:
        raise SystemExit("Expected exactly one compact spawn anchor: " + marker[:60])
    s = s.replace(marker, replacement)
scanner.write_text(s)

"""Reuse the strict task reader for paired CLI session files in the staged core."""
from pathlib import Path
import sys

engine = Path(sys.argv[1]).resolve(strict=True)
path = engine / "FolderScannerIO.swift"
if not engine.name.startswith("engine.") or path.is_symlink() or path.stat().st_nlink != 1:
    raise SystemExit("Expected a private scanner copy")
s = path.read_text()
for old, new in [
    ("private let taskProvider: Provider?", "private let taskProvider: Provider?\n    private let clineSessions: Bool"),
    ("includeCompressed: Bool = false, expandedBudget:", "clineSessions: Bool = false, includeCompressed: Bool = false, expandedBudget:"),
    ("if let taskProvider, !taskProvider.acceptsTaskFolder(url)",
     """self.clineSessions = clineSessions
        if clineSessions {
            guard taskProvider == .cline, url.path.hasSuffix("/.cline/data/sessions") else { throw LocalError.notPermitted }
        } else if let taskProvider, !taskProvider.acceptsTaskFolder(url)"""),
    ("guard taskProvider.acceptsTaskFolder(actual),",
     """guard (clineSessions ? actual.path.hasSuffix("/.cline/data/sessions") : taskProvider.acceptsTaskFolder(actual)),"""),
    ("let matches = (piRoot == nil || piDepth > 0) && (provider.accepts(name) || archive)",
     """let matches = clineSessions ? (depth == 1 && (name == path + ".json" || name == path + ".messages.json"))
                : (piRoot == nil || piDepth > 0) && (provider.accepts(name) || archive)""")
]:
    if s.count(old) != 1:
        raise SystemExit("Recheck staged CLI reader integration: " + old)
    s = s.replace(old,new)
path.write_text(s)

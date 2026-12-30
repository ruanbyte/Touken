"""Add Guardian ownership checks exclusively to a staged Preview build."""
import sys
from pathlib import Path

engine=Path(sys.argv[1]).resolve(strict=True)
if not engine.name.startswith("engine.") or engine.parent == Path(__file__).resolve().parent:
    raise SystemExit("Expected a private staging folder")

scanner=engine/"FolderScanner.swift"
reader=engine/"FolderScannerIO.swift"
for target in (scanner,reader):
    if target.is_symlink() or target.stat().st_nlink!=1:
        raise SystemExit("Expected a private source file")

def replace(source, old, new):
    if source.count(old)!=1:
        raise SystemExit(f"Expected exactly one Guardian anchor for {old[:70]}")
    return source.replace(old,new)

io=replace(reader.read_text(),"    var remainingWitnesses = 100_000",
           "    var remainingReviewTurns = 100_000\n    var remainingWitnesses = 100_000")
# A rejected link or failed open has no parser cursor. Attribute it during
# discovery without opening it again or following an untrusted path.
for mark,replacement in [
    ("    func note(_ error: Error) {", """    var failedArchives=[String:PreviewArchiveDiagnostic.Reason]()
    func note(_ error: Error, file:FolderFile?=nil) {
        if let file, file.compressed {
            switch error {
            case LocalError.tooLarge: failedArchives[file.path] = .capacity
            case is ImportIssue: failedArchives[file.path] = .invalid
            default: failedArchives[file.path] = .inaccessible
            }
        }"""),
    ("            issues.formUnion(archive.issues)", """            issues.formUnion(archive.issues)
            for (path,reason) in archive.failedArchives {
                failedArchives[Self.secondaryPrefix + path]=reason
            }"""),
    ("            guard fstatat(fd, name, &s, AT_SYMLINK_NOFOLLOW) == 0, s.st_dev == device else {",
     """            guard fstatat(fd, name, &s, AT_SYMLINK_NOFOLLOW) == 0, s.st_dev == device else {
                if archive {failedArchives[path == "." ? name : path + "/" + name] = .inaccessible}"""),
    ("                // inflate or write to a compressed file inside the grant.",
     """                // inflate or write to a compressed file inside the grant.
                if includeCompressed {failedArchives[relative] = .unsupported}"""),
    ("                guard (s.st_mode & S_IFMT) == S_IFREG, s.st_nlink == 1 else { issues.insert(.inaccessible); continue }",
     """                guard (s.st_mode & S_IFMT) == S_IFREG, s.st_nlink == 1 else {
                    if archive {failedArchives[relative] = .inaccessible}
                    issues.insert(.inaccessible); continue
                }"""),
]:
    io=replace(io,mark,replacement)
source=scanner.read_text()
if source.count("reader.note(error)") != 4:
    raise SystemExit("Expected file-scoped scanner errors")
source=source.replace("reader.note(error)", "reader.note(error,file:file)")
for mark, replacement in [
    ("        var packed: [Progress] = []",
     "        failedArchives=reader.failedArchives\n        var packed: [Progress] = []"),
    ("                var parallel = CodexParallelHistory()",
     "                var parallel = CodexParallelHistory()\n                var checkpoints = CompactionCheckpoints()"),
    ("                    try parallel.recover(cursor.witnesses,header:header,batch:&batch,limit:min(capacity,50_000))",
     """                    let beforeRecovery=batch.skipped
                    try parallel.recover(cursor.witnesses,header:header,batch:&batch,limit:min(capacity,50_000))
                    cursor.dates.confirmed = checkpoints.resolve(cursor.witnesses,header:header,parallel:parallel,batch:&batch)
                    // Recovery retracts skips. Keep their dates as conservative outer bounds.
                    cursor.dates.skipped -= beforeRecovery - batch.skipped"""),
    ("private struct Progress {", """private struct Progress {
    var reviewHistory:ReviewHistory?
    var rejectedReview=false
    var dates=ArchiveDates()"""),
    ("                        let header = try CodexHeader(line,compressed:file.compressed)",
     """                        if includeCompressed {
                            cursor.rejectedReview=ArchiveDates.isReviewWithHistory(line)
                        }
                        if cursor.rejectedReview {
                            cursor.reviewHistory=try ReviewHistory(line)
                        }
                        let header = try cursor.reviewHistory?.header ?? CodexHeader(line,compressed:file.compressed)
                        cursor.rejectedReview=false"""),
    ("                catch { cursor.issues.insert(.invalid) }",
     """                catch {
                    cursor.issues.insert(.invalid)
                    if cursor.rejectedReview {
                        cursor.dates=try ArchiveDates.reviewDates(reader,fd:fd,size:size,compressed:file.compressed)
                    }
                }"""),
    ("                        cursor.offset = cursor.bodyStart",
     """                        cursor.offset = cursor.bodyStart
                        cursor.reviewHistory?.position=1"""),
    ("                cursor.header = previous.header",
     """                cursor.header = previous.header
                cursor.reviewHistory=previous.reviewHistory"""),
    ("                        cursor.skipped = 0","                        cursor.skipped = 0\n                        cursor.dates=ArchiveDates()"),
    ("                cursor.skipped = previous.skipped", "                cursor.skipped = previous.skipped\n                cursor.dates=previous.dates"),
    ("                                do { try cursor.rollout?.process(line, batch: &batch) }",
     """                                if singleArchive, let header=cursor.header {checkpoints.observe(line,header:header)}
                                let skippedBefore=batch.skipped
                                do {
                                    try cursor.rollout?.process(line, batch: &batch)
                                    if file.compressed && batch.skipped > skippedBefore {
                                        cursor.dates.include(line,rejected:batch.skipped-skippedBefore)
                                    }
                                }"""),
    ("                                    if singleArchive, let header = cursor.header",
     """                                    if file.compressed {cursor.dates.include(line,rejected:1)}
                                    if singleArchive, let header = cursor.header"""),
    ("        if includeCompressed && !pending.isEmpty {",
     """        unscopedWarning = !reader.issues.isDisjoint(with:[.ancestry,.invalid])
        if includeCompressed && !pending.isEmpty {"""),
    ("        if !pending.isEmpty {\n            reader.issues.insert(.ancestry)",
     "        if !pending.isEmpty {\n            unscopedWarning = true\n            reader.issues.insert(.ancestry)"),
    ("        reader.issues.formUnion(merged.signals.issues)",
     """        if reader.issues.contains(.invalid) || !merged.signals.issues.isEmpty {unscopedWarning = true}
        reader.issues.formUnion(merged.signals.issues)"""),
    ("                                        chain.invalid = true\n                                        return",
     "                                        cursor.dates.unknown = true\n                                        chain.invalid = true\n                                        return"),
    ("                                    do { try chain.accept(line,header:header) }\n                                    catch { chain.invalid = true }",
     """                                    do { try chain.accept(line,header:header) }
                                    catch {
                                        if line.object("payload")?.field("type") != "token_count" {cursor.dates.unknown=true}
                                        chain.invalid = true
                                    }"""),
    ("    private var previous = FolderState()",
     "    private var reviewLedger:Ledger?\n    private var previous = FolderState()"),
    ("        try Task.checkCancellation()\n        guard !policy.paused else { throw LocalError.notPermitted }",
     "        defer {reviewLedger=nil}\n        try Task.checkCancellation()\n        guard !policy.paused else { throw LocalError.notPermitted }"),
    ("        var report = try state.collect(reader, provider: provider, limits:limits, notify: progress)",
     """        state.reviewLedger=reviewLedger
        var report = try state.collect(reader, provider: provider, limits:limits, notify: progress)
        state.reviewLedger=nil"""),
    ("private struct FolderState {","""private struct FolderState {
    var unscopedWarning=false
    var failedArchives=[String:PreviewArchiveDiagnostic.Reason]()
    var reviewLedger:Ledger?"""),
    ("    var archiveChain:CodexArchiveChain?","""    var archiveChain:CodexArchiveChain?
    var guardian:GuardianProof?
    var reviewTurns=ReviewTurns()"""),
    ("                reader.remainingWitnesses -= cursor.witnesses.values.count",
     """                reader.remainingReviewTurns -= cursor.reviewTurns.ids.count
                reader.remainingWitnesses -= cursor.witnesses.values.count"""),
    ("                        cursor.witnesses = CodexWitnesses()",
     """                        cursor.witnesses = CodexWitnesses()
                        cursor.reviewTurns=ReviewTurns()"""),
    ("                cursor.witnesses = previous.witnesses",
     """                cursor.witnesses = previous.witnesses
                cursor.reviewTurns=previous.reviewTurns"""),
    ("                        cursor.header = header",
     """                        cursor.header = header
                        if header.archiveSubagent {cursor.guardian=GuardianProof(line,header:header)}"""),
    ("                                if includeCompressed { cursor.witnesses.observe(line,reader:reader) }",
     """                                if includeCompressed {
                                    cursor.witnesses.observe(line,reader:reader)
                                    cursor.reviewTurns.observe(line,reader:reader)
                                    do {
                                        if try cursor.reviewHistory?.inherited(line)==true {return}
                                    } catch {
                                        cursor.stopped=true
                                        batch.skip(.invalid)
                                        return
                                    }
                                }"""),
    ("                                    cursor.witnesses.observe(line,reader:reader)\n                                    guard !chain.invalid",
     """                                    cursor.witnesses.observe(line,reader:reader)
                                    cursor.reviewTurns.observe(line,reader:reader)
                                    cursor.guardian?.observe(line)
                                    cursor.dates.include(line)
                                    guard !chain.invalid"""),
    ("        for copies in candidates.values {\n            try Task.checkCancellation()",
     """        let reviews=try confirmedReviews(next,sources:sources,shared:shared,reader:reader)
        for copies in candidates.values {
            try Task.checkCancellation()"""),
    ("let parent = header.parent, let roots = sources[parent],",
     """let parent = header.parent,
                  let roots = sources[parent] ?? (reviews.contains(header.id) ? [] : nil),"""),
    ("        if !(report?.conflicts.isEmpty ?? true) { reader.issues.insert(.conflict) }",
     """        if includeCompressed, let ledger=reviewLedger,let original=report,!original.rows.isEmpty {
            report=try reconcileReturningParents(original,files:next,ledger:ledger,reader:reader)
        }
        if !(report?.conflicts.isEmpty ?? true) { reader.issues.insert(.conflict) }"""),
    ("private struct LegacyRoot:Codable {","private struct LegacyRoot:Codable {\n    let reviewTurns:ReviewTurns"),
    ("        mayMatch = c.witnesses.mayMatchHistory","        reviewTurns=c.reviewTurns\n        mayMatch = c.witnesses.mayMatchHistory"),
    ("        let measurements:[[Int]]","        let measurements:[[Int]]\n        let reviewTurns:ReviewTurns"),
    ("            try cursor.witnesses.restore(root,reader:reader)",
     "            cursor.reviewTurns=root.reviewTurns\n            try cursor.witnesses.restore(root,reader:reader)"),
    ("                cursor.witnesses.incomplete = member.incomplete",
     "                cursor.reviewTurns=member.reviewTurns\n                cursor.witnesses.incomplete = member.incomplete"),
    ("incomplete:c.witnesses.incomplete,measurements:figures)",
     "incomplete:c.witnesses.incomplete,measurements:figures,reviewTurns:c.reviewTurns)"),
    ("                   priorImage.archiveKey == key,priorImage.archiveDigest",
     "                   priorImage.format == image.format,priorImage.archiveKey == key,priorImage.archiveDigest"),
]:
    source=replace(source,mark,replacement)

# Keep old, optional evidence from being reused without its turn witnesses.
source=replace(source,"PreviewResume.Image(format:1,","PreviewResume.Image(format:5,")
source=replace(source,"image.format == 1,image.provider","image.format == 5,image.provider")
reader.write_text(io)
scanner.write_text(source+"\n"+Path(__file__).with_suffix(".swift").read_text())

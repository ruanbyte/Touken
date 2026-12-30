import Darwin
import Foundation

/// A user-launched, single-session status line. The app never runs Claude or
/// modifies its settings. Only reports created here are eligible for writing.
public enum ClaudeStatusLine {
    public static func create(at url:URL, marker:UUID) throws -> FolderIdentity {
        let path = SelectedFile.noFollowURL(url)
        guard url.isFileURL, url.pathExtension == "json",
              !url.pathComponents.contains(".."), !url.path.utf8.contains(0),
              !["auth.json","oauth_creds.json","settings.json","credentials.json","settings.local.json",".claude.json"]
                .contains(url.lastPathComponent.lowercased()) else { throw LocalError.invalid }
        let fd = path.withUnsafeFileSystemRepresentation {
            $0.map { Darwin.open($0,O_RDWR|O_EXCL|O_CREAT|O_NOFOLLOW_ANY|O_CLOEXEC,0o600) } ?? -1
        }
        guard fd >= 0 else { throw LocalError.notPermitted }
        defer { Darwin.close(fd) }
        var info = stat()
        let initial = Data(#"{"rate_limits":{"_tc":"\#(marker.uuidString)"}}"#.utf8)
        guard initial.withUnsafeBytes({ Darwin.write(fd,$0.baseAddress,initial.count) }) == initial.count,
              fstat(fd,&info) == 0, info.st_nlink == 1 else { throw LocalError.invalid }
        return FolderIdentity(fd,info)
    }

    private static func quote(_ value:String) -> String {
        "'" + value.replacingOccurrences(of:"'",with:"'\\''") + "'"
    }

    public static func launchCommand(for url:URL,identity:FolderIdentity,marker:UUID) throws -> String {
        let path = SelectedFile.noFollowURL(url)
        guard !path.path.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains),
              let report = try? SelectedFile.contents(path,extension:"json",limit:2048,expected:identity),
              let object = try JSONSerialization.jsonObject(with:report.data) as? [String:Any],
              let limits = object["rate_limits"] as? [String:Any],limits["_tc"] as? String == marker.uuidString
        else { throw LocalError.notPermitted }
        var info = stat()
        guard lstat(path.path,&info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            throw LocalError.notPermitted
        }
        let command = "/usr/bin/perl -MJSON::PP -MFcntl=:DEFAULT,:flock -e " +
            quote(writer) + " -- " + quote(path.path) + " " + marker.uuidString + " \(info.st_dev) \(info.st_ino)"
        let config = try JSONSerialization.data(withJSONObject:["statusLine":["type":"command","command":command]],
                                               options:[.withoutEscapingSlashes,.sortedKeys])
        return "claude --settings " + quote(String(decoding:config,as:UTF8.self))
    }

    // Single-quote both shells independently. No session arguments, credentials,
    // user text or workspace paths from stdin can reach the file or the terminal.
    // Compare canonical output before writing so a redraw cannot renew stale data.
    private static let writer = #"""
    use strict; my ($file,$key,$dev,$ino)=@ARGV; local $/; my $j=JSON::PP->new->utf8->canonical;
    my $in=eval { $j->decode(<STDIN>)->{rate_limits} };
    my %out=(_tc=>$key); my @labels;
    for my $slot (qw(five_hour seven_day)) {
      my $row=eval { $in->{$slot} }; next unless ref($row) eq "HASH";
      my ($p,$t)=@$row{qw(used_percentage resets_at)};
      next unless $j->encode([$p,$t]) =~ /^\[\d+(?:\.\d+)?,\d+\]$/ && $p<=100 && $t>time && $t<=253402300799;
      $out{$slot}={used_percentage=>0+$p,resets_at=>0+$t};
      push @labels,($slot eq "five_hour" ? "5h " : "7d ").(100-$p)."% left";
    }
    print @labels ? join(" | ",@labels) : "Claude Code";
    sysopen(my $f,$file,O_RDWR|O_NOFOLLOW|O_NONBLOCK) or exit;
    flock($f,LOCK_EX) or exit; my @s=stat($f);
    exit unless -f _ && $s[0] eq $dev && $s[1] eq $ino && $s[3]==1 && $s[4]==$< && !($s[2]&077) && $s[7]<=2048;
    my $old=<$f>; exit unless eval { $j->decode($old)->{rate_limits}{_tc} eq $key };
    my $new=$j->encode({rate_limits=>\%out}); exit if $new eq $old;
    seek($f,0,0) or exit; print $f $new or exit; truncate($f,length($new));
    """#.split(separator:"\n").joined(separator:" ")
}

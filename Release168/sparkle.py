"""Embed the pinned Sparkle SDK. No downloads, key generation, uploads or publication."""
import base64
import hashlib
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys

# https://raw.githubusercontent.com/sparkle-project/Sparkle/2.11.1/Package.swift
DIGEST = 'a2117a9371eae8058cee212525e16c0613b553ab068e66e70642e3b0a3ef9628'
SDK = Path('Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework')


def prepare(archive, work):
    data = archive.read_bytes()
    if hashlib.sha256(data).hexdigest() != DIGEST:
        raise ValueError('需要官方 Sparkle 2.11.1 SwiftPM ZIP，校验不符')
    work.mkdir(mode=0o700)
    # Only unpack the bytes we checked.
    package = work/'verified.zip'
    package.write_bytes(data)
    subprocess.run(['/usr/bin/ditto', '-x', '-k', package, work], check=True)
    package.unlink()


def config(path):
    values = plistlib.loads(path.read_bytes())
    live = values.get('FeedPublished', False)
    if type(live) is not bool or set(values)-{'FeedPublished'} != {'Owner', 'PublicKey', 'SigningIdentity', 'Track'}:
        raise ValueError('更新配置需要 Owner、PublicKey、SigningIdentity 和 Track，可选布尔值 FeedPublished')
    owner, key, identity, track = (values[k] for k in ('Owner', 'PublicKey', 'SigningIdentity', 'Track'))
    if not (re.fullmatch('[A-Za-z0-9][A-Za-z0-9-]{0,38}', owner)
            and re.fullmatch(r'Developer ID Application: .+ \([A-Z0-9]{10}\)', identity)
            and track in ('stable', 'beta') and len(base64.b64decode(key, validate=True)) == 32):
        raise ValueError('需要 GitHub 用户名、正式更新公钥、Developer ID Application 身份和 stable 或 beta')
    return identity, dict(ToukenUpdateTrack=track, TokenPreviewChannel=track.title(), ToukenFeedPublished=live,
                          SUFeedURL=f'https://raw.githubusercontent.com/{owner}/Touken/updates/appcast.xml',
                          SUPublicEDKey=key, SURequireSignedFeed=True, SURequireFeedBundleIdentifier=True,
                          SUSignedFeedFailureExpirationInterval=0, SUAllowsKeyRotationBeforeExtraction=False,
                          SUVerifyUpdateBeforeExtraction=True, SUAllowsPackageUpdates=False,
                          SUEnableSystemProfiling=False, SUEnableAutomaticChecks=False,
                          SUAutomaticallyUpdate=False, SUAllowsAutomaticUpdates=True, SUScheduledCheckInterval=86400)


def copy_framework(work, contents):
    framework = contents/'Frameworks/Sparkle.framework'
    framework.parent.mkdir(exist_ok=True)
    # The release workspace is private (umask 077), the installed bundle may
    # be shared by users of /Applications. Only normalize the staged files.
    framework.parent.chmod(0o755)
    license_path = contents/'Resources/Sparkle-LICENSE.txt'
    shutil.copyfile(work/'LICENSE', license_path)
    license_path.chmod(0o644)
    subprocess.run(['/usr/bin/ditto', '--norsrc', work/SDK, framework], check=True)
    return framework


def embed(work, app, settings):
    contents = app/'Contents'
    plist = contents/'Info.plist'
    info = plistlib.loads(plist.read_bytes())
    if info['CFBundleIdentifier'] != 'local.interaction.tokenpreview.live' or app.name != 'Touken.app':
        raise ValueError('验证版不能连接正式更新源')
    identity, updates = config(Path(settings))
    plist.write_bytes(plistlib.dumps({**info, **updates}))
    framework = copy_framework(work,contents)
    nested = framework/'Versions/B'
    sign = ['/usr/bin/codesign', '--force', '--sign', identity, '--options', 'runtime',
            '--timestamp']
    for target in ('XPCServices/Installer.xpc', 'XPCServices/Downloader.xpc', 'Autoupdate', 'Updater.app'):
        flags = ['--preserve-metadata=entitlements'] if target.endswith('Downloader.xpc') else []
        subprocess.run([*sign, *flags, nested/target], check=True)
    for target in (framework, app):
        subprocess.run([*sign, target], check=True)
    subprocess.run(['/usr/bin/codesign', '--verify', '--deep', '--strict', app], check=True)
    report = subprocess.check_output(['/usr/bin/codesign', '-dvv', app], stderr=subprocess.STDOUT, text=True)
    if 'Authority=' + identity not in report.splitlines() or 'Timestamp=' not in report:
        raise ValueError('未找到正式签名身份或安全时间戳')


if __name__ == '__main__':
    if sys.argv[1] == 'prepare':
        prepare(Path(sys.argv[2]), Path(sys.argv[3]))
    elif sys.argv[1] == 'validate':
        config(Path(sys.argv[2]))
    elif sys.argv[1] == 'embed':
        embed(Path(sys.argv[2]), Path(sys.argv[3]), sys.argv[4])
    else:
        sys.exit('Expected prepare or embed')

"""Build and verify a local Sparkle appcast from finished Touken ZIPs. No publishing."""
import argparse
import base64
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import xml.etree.ElementTree as XML
import zipfile

BUNDLE = 'local.interaction.tokenpreview.live'
NAMESPACE = 'http://www.andymatuschak.org/xml-namespaces/sparkle'
XML.register_namespace('sparkle', NAMESPACE)
S = '{' + NAMESPACE + '}'
ENTRY = 'Touken.app/Contents/Info.plist'
FEED = r'https://raw\.githubusercontent\.com/([A-Za-z0-9][A-Za-z0-9-]{0,38})/Touken/updates/appcast\.xml'
NAME = r'[A-Za-z0-9][A-Za-z0-9._-]*'


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def build_number(value):
    require(isinstance(value, str) and re.fullmatch(r'(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}', value),
            '构建号必须为三段数字')
    number = tuple(map(int, value.split('.')))
    require(max(number) <= 0xFFFFFFFF, '构建号超出应用支持的整数范围')
    require(number >= (168, 0, 44), '版本早于 Touken 更新机制')
    return number


def package(track, inputs):
    tag, path, notes = inputs
    path = Path(path).resolve(strict=True)
    require(re.fullmatch(NAME, tag) and re.fullmatch(NAME + r'\.zip', path.name), '发布标签或 ZIP 名称无效')
    with zipfile.ZipFile(path) as archive:
        require(archive.namelist().count(ENTRY) == 1 and archive.getinfo(ENTRY).file_size <= 1024 * 1024,
                '需要一个包含 Touken.app 的 ZIP')
        info = plistlib.loads(archive.read(ENTRY))
    require(info['CFBundleIdentifier'] == BUNDLE and info['ToukenUpdateTrack'] == track,
            '应用标识或更新渠道不匹配')
    require(info.get('ToukenFeedPublished') is True, '包未启用在线更新')
    require(all(info.get(k) is True for k in ('SURequireSignedFeed', 'SURequireFeedBundleIdentifier',
                                              'SUVerifyUpdateBeforeExtraction'))
            and info.get('SUAllowsPackageUpdates') is False
            and info.get('SUSignedFeedFailureExpirationInterval') == 0, '包未启用全部签名检查')
    host = re.fullmatch(FEED, info['SUFeedURL'])
    require(host and len(base64.b64decode(info['SUPublicEDKey'], validate=True)) == 32, '更新地址或公钥无效')
    number = build_number(info['CFBundleVersion'])
    short, minimum = info['CFBundleShortVersionString'], info['LSMinimumSystemVersion']
    require(re.fullmatch(r'[0-9]+(?:\.[0-9]+){1,2}', short) and re.fullmatch(r'[0-9]+(?:\.[0-9]+){1,2}', minimum),
            '显示版本或系统版本无效')
    text = Path(notes).read_text(encoding='utf-8').strip()
    require(0 < len(text) <= 16000, '请提供简短的纯文本更新说明')
    item = XML.Element('item')
    XML.SubElement(item, 'title').text = f'Touken {short} · {track.title()} ({info["CFBundleVersion"]})'
    XML.SubElement(item, S+'version').text = info['CFBundleVersion']
    XML.SubElement(item, S+'shortVersionString').text = short
    XML.SubElement(item, S+'minimumSystemVersion').text = minimum
    if track == 'beta':
        XML.SubElement(item, S+'channel').text = 'beta'
    XML.SubElement(item, 'description', {S+'format': 'plain-text'}).text = text
    url = f'https://github.com/{host[1]}/Touken/releases/download/{tag}/{path.name}'
    XML.SubElement(item, 'enclosure', url=url, length=str(path.stat().st_size), type='application/octet-stream')
    return number, item, path, info['SUFeedURL'], info['SUPublicEDKey']


def check_history(previous, items):
    require(previous.findtext(S+'bundleIdentifier') == BUNDLE, '旧清单的应用标识不匹配')
    old = {}
    for item in previous.findall('item'):
        track = item.findtext(S+'channel', 'stable')
        require(track in ('stable', 'beta') and track not in old, '旧清单有重复或未知渠道')
        old[track] = (build_number(item.findtext(S+'version')), item.find('enclosure').attrib)
    require(old, '旧清单缺少版本')
    if 'stable' in old:
        require('stable' in items, '发布 Beta 时必须保留原 Stable')
    if 'beta' in old and 'beta' not in items:
        require(items['stable'][0] > old['beta'][0], '不能删除仍然较新的 Beta')
    latest = max(n for n, _ in old.values())
    for track, (number, item, *_) in items.items():
        if track in old and number == old[track][0]:
            require(item.find('enclosure').attrib == old[track][1], '同号版本不允许更换包或下载地址')
        else:
            require(number > latest, '新构建号必须高于两个渠道的已有版本')
    return '.'.join(map(str, latest))


def release_feed(tool, app, tag, notes, prior, out, updates):
    """Build the new feed and return the highest verified previous build, if any."""
    track = updates['track']
    require(track in ('stable','beta'), '无效更新渠道')
    inputs = (tag,app,notes)
    options = SimpleNamespace(sign_update=tool,account='Touken',key_stdin=False,previous=prior,
                              stable=None,beta=None,out=out,release=updates)
    setattr(options,track,inputs)
    return create(options)


def carry_stable(previous,items,updates):
    # Only called after sign_update verifies the original bytes. Never reconstruct
    # a prior stable ZIP or trust an unverified item from the network.
    entries = previous.findall('item')
    require(1<=len(entries)<=2, '旧清单条目数量不符')
    number = items[updates['track']][0]
    owner = updates['owner']
    for old in entries:
        version = build_number(old.findtext(S+'version'))
        require(number>version,'新构建号必须高于所有已发布版本')
        links = old.findall('enclosure')
        require(len(links)==1 and re.fullmatch(
            re.escape(f'https://github.com/{owner}/Touken/releases/download/')+NAME+'/'+NAME+r'\.zip',
            links[0].get('url','')) and len(base64.b64decode(links[0].get(S+'edSignature',''),validate=True))==64,
            '旧清单的下载地址或签名无效')
        if updates['track']=='beta' and old.find(S+'channel') is None:
            items['stable'] = (version,old,None,*items['beta'][3:])


# sign_update --verify uses the current signing identity. Check the ZIP against
# its *embedded* public key too, so a wrong Keychain account fails before release.
VERIFY_ZIP = """
import CryptoKit
import Foundation
let a = CommandLine.arguments
guard let pub = Data(base64Encoded: a[1]), let sig = Data(base64Encoded: a[2]),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: pub),
      let bytes = try? Data(contentsOf: URL(fileURLWithPath: a[3]), options: .mappedIfSafe),
      key.isValidSignature(sig, for: bytes) else { exit(1) }
"""


def create(options):
    require(options.out.name == 'appcast.xml' and not options.out.exists(), '输出须为新的 appcast.xml')
    items = {t: package(t, inputs) for t in ('stable', 'beta') if (inputs := getattr(options, t))}
    require(items and len({row[0] for row in items.values()}) == len(items), '至少提供一个包，且两个渠道的构建号不能相同')
    require(len({row[3:] for row in items.values()}) == 1, '两个渠道的地址与公钥必须一致')
    release = getattr(options,'release',None)
    if release:
        require(set(items)=={release['track']} and items[release['track']][3:]==(
            'https://raw.githubusercontent.com/'+release['owner']+'/Touken/updates/appcast.xml',
            release['key']), '更新目标与包内配置不一致')
    identity, secret = ['--account', options.account], None
    if options.key_stdin:
        require(not sys.stdin.isatty(), '请通过管道提供签名密钥')
        secret = sys.stdin.buffer.read(256).strip()
        require(len(base64.b64decode(secret, validate=True)) == 32, '需要 Sparkle 生成的 32 字节种子')
        identity = ['--ed-key-file', '-']

    def sign(*args):
        proc = subprocess.run([options.sign_update, *identity, *args], input=secret, capture_output=True)
        require(proc.returncode == 0, 'Sparkle 签名或验签失败，请核对密钥与原始文件')
        return proc.stdout.decode().strip()

    with tempfile.TemporaryDirectory(dir=options.out.parent) as work:
        target = Path(work) / 'appcast.xml'
        if options.previous:
            target.write_bytes(options.previous.read_bytes())
            sign('--verify', target)
            previous = XML.parse(target).getroot().find('channel')
            require(previous is not None, '旧清单格式不正确')
            if release:
                carry_stable(previous,items,release)
        root = XML.Element('rss', version='2.0')
        channel = XML.SubElement(root, 'channel')
        XML.SubElement(channel, 'title').text = 'Touken'
        XML.SubElement(channel, S+'bundleIdentifier').text = BUNDLE
        for _, item, path, _, public in sorted(items.values(), reverse=True):
            if path is None:
                channel.append(item)
                continue
            sig = sign('-p', path)
            require(subprocess.run(['/usr/bin/swift', '-e', VERIFY_ZIP, public, sig, path]).returncode == 0,
                    '签名与应用内置公钥不匹配')
            item.find('enclosure').set(S+'edSignature', sig)
            channel.append(item)
        previous_build = check_history(previous, items) if options.previous else None
        XML.indent(root)
        XML.ElementTree(root).write(target, encoding='utf-8', xml_declaration=True)
        XML.parse(target)
        sign('-p', target)
        sign('--verify', target)
        with options.out.open('xb') as dest:
            dest.write(target.read_bytes())
        return previous_build


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--sign-update', type=Path, required=True, help='Sparkle bin/sign_update')
    key = parser.add_mutually_exclusive_group(required=True)
    key.add_argument('--account', help='Sparkle Keychain account')
    key.add_argument('--key-stdin', action='store_true', help='read signing key from a pipe')
    history = parser.add_mutually_exclusive_group(required=True)
    history.add_argument('--first', action='store_true', help='first publication only')
    history.add_argument('--previous', type=Path, help='last signed appcast.xml')
    for track in ('stable', 'beta'):
        parser.add_argument('--' + track, nargs=3, metavar=('TAG', 'ZIP', 'NOTES'))
    parser.add_argument('--out', required=True, type=Path)
    options = parser.parse_args()
    try:
        create(options)
    except (ValueError, OSError, TypeError, KeyError, AttributeError, zipfile.BadZipFile,
            XML.ParseError, plistlib.InvalidFileException) as exc:
        parser.error(str(exc))
    print('已生成并验证本地更新清单，未发布', options.out)


if __name__ == '__main__':
    main()

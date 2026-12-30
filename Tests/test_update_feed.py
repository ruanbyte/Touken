"""Offline Sparkle tests with an ephemeral update key. Signing a probe is opt-in."""
import base64
import os
from pathlib import Path
import plistlib
import secrets
import shutil
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as XML
from zipfile import ZipFile

SCRIPT = Path(__file__).resolve().parents[1] / 'Release168/update_feed.py'
SIGN = os.environ.get('SPARKLE_SIGN_UPDATE')
S = '{http://www.andymatuschak.org/xml-namespaces/sparkle}'
BUNDLE = 'local.interaction.tokenpreview.live'


@unittest.skipUnless(SIGN, 'Provide SPARKLE_SIGN_UPDATE to run the Sparkle integration tests')
class UpdateFeed(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        seed = secrets.token_bytes(32)
        cls.key = base64.b64encode(seed) + b'\n'
        cls.public = subprocess.check_output(['/usr/bin/swift', '-e', """
            import Foundation
            import CryptoKit
            let key = try Curve25519.Signing.PrivateKey(rawRepresentation: FileHandle.standardInput.readDataToEndOfFile())
            print(key.publicKey.rawRepresentation.base64EncodedString())
        """], input=seed).decode().strip()

    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix='feed-')
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name)
        (self.work/'notes.txt').write_text('用量与额度 <Beta> & Stable')

    def package(self, track='stable', build='168.0.44', **overrides):
        info = dict(CFBundleIdentifier=BUNDLE, CFBundleVersion=build, CFBundleShortVersionString='0.168.0',
                    LSMinimumSystemVersion='26.0', ToukenUpdateTrack=track, ToukenFeedPublished=True, SUPublicEDKey=self.public,
                    SURequireSignedFeed=True, SURequireFeedBundleIdentifier=True, SUVerifyUpdateBeforeExtraction=True,
                    SUSignedFeedFailureExpirationInterval=0, SUAllowsPackageUpdates=False,
                    SUFeedURL='https://raw.githubusercontent.com/Example/Touken/updates/appcast.xml')
        info.update(overrides)
        if info['ToukenFeedPublished'] is None:
            del info['ToukenFeedPublished']
        name = f'Touken-{build}-{track}.zip'
        with ZipFile(self.work/name, 'w') as archive:
            archive.writestr('Touken.app/Contents/Info.plist', plistlib.dumps(info))
        return ['--'+track, 'v'+build, name, 'notes.txt']

    def generate(self, *args, previous=None, fail=None):
        dest = Path(tempfile.mkdtemp(dir=self.work)) / 'appcast.xml'
        history = ['--previous', previous] if previous else ['--first']
        cmd = [sys.executable, '-IB', SCRIPT, '--sign-update', SIGN, '--key-stdin', *history, *args, '--out', dest]
        result = subprocess.run(cmd, input=self.key, cwd=self.work, capture_output=True)
        self.assertNotIn(self.key.strip(), result.stderr + result.stdout)
        if fail:
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(fail, result.stderr.decode())
            self.assertFalse(dest.exists())
        else:
            self.assertEqual(result.returncode, 0, result.stderr.decode())
        return dest

    def verify(self, path, *signature):
        return subprocess.run([SIGN, '--ed-key-file', '-', '--verify', path, *signature],
                              input=self.key, cwd=self.work, capture_output=True).returncode

    def test_channels_and_signatures(self):
        stable = self.package()
        beta = self.package('beta', '168.0.100')
        first = self.generate(*stable)
        feed = self.generate(*stable, *beta, previous=first)
        self.assertEqual(self.verify(feed), 0)
        channel = XML.parse(feed).find('channel')
        self.assertEqual(channel.findtext(S+'bundleIdentifier'), BUNDLE)
        items = channel.findall('item')
        self.assertEqual([(i.findtext(S+'version'), i.findtext(S+'channel')) for i in items],
                         [('168.0.100', 'beta'), ('168.0.44', None)])
        self.assertEqual(items[0].findtext('description'), '用量与额度 <Beta> & Stable')
        for item, args in zip(items, [beta, stable]):
            package = self.work / args[2]
            enclosure = item.find('enclosure')
            expected = f'https://github.com/Example/Touken/releases/download/{args[1]}/{args[2]}'
            self.assertEqual(enclosure.get('url'), expected)
            sig = enclosure.get(S+'edSignature')
            self.assertEqual(self.verify(package, sig), 0)
            with package.open('ab') as f:
                f.write(b'x')
            self.assertNotEqual(self.verify(package, sig), 0)
        feed.write_bytes(feed.read_bytes().replace(b'<title>Touken', b'<title>Changed'))
        self.generate(*stable, previous=feed, fail='验签失败')

    def test_preserve_stable_and_no_downgrade(self):
        stable, beta = self.package(), self.package('beta', '168.0.46')
        feed = self.generate(*stable, *beta)
        self.generate(*beta, previous=feed, fail='保留原 Stable')
        self.generate(*stable, previous=feed, fail='不能删除')
        self.generate(*stable, *self.package('beta', '168.0.45'), previous=feed, fail='新构建号')
        self.generate(*self.package(build='168.0.47'), previous=feed)
        with ZipFile(self.work/stable[2], 'a') as archive:
            archive.writestr('extra', 'changed')
        self.generate(*stable, *beta, previous=feed, fail='同号版本')

    def test_offline_build_cannot_replace_a_working_updater(self):
        for flag in (False,None,1,'true'):
            with self.subTest(flag=flag):
                self.generate(*self.package(ToukenFeedPublished=flag),fail='未启用在线更新')

    def test_beta_first_and_missing_fields(self):
        first = self.generate(*self.package('beta'))
        self.assertEqual(XML.parse(first).findtext('channel/item/'+S+'channel'), 'beta')
        self.generate(*self.package('stable', '168.0.45'), previous=first)
        self.generate(fail='至少提供')
        self.generate(*self.package(), *self.package('beta'), fail='构建号不能相同')
        self.generate(*self.package(build='168.0.43'), fail='早于')
        self.generate(*self.package(build='168.0.4294967296'), fail='整数范围')
        self.generate(*self.package(ToukenUpdateTrack='beta'), fail='渠道不匹配')
        self.generate(*self.package(CFBundleIdentifier='other'), fail='标识')
        self.generate(*self.package(SUFeedURL='http://example.invalid'), fail='更新地址')
        self.generate(*self.package(SURequireSignedFeed=False), fail='签名检查')
        self.generate(*self.package(SUSignedFeedFailureExpirationInterval=86400), fail='签名检查')
        self.generate(*self.package(SUPublicEDKey=base64.b64encode(secrets.token_bytes(32)).decode()),
                      fail='内置公钥不匹配')



    def test_publisher_signs_beta_without_replacing_stable(self):
        import runpy
        from types import SimpleNamespace
        lib = runpy.run_path(str(SCRIPT))
        # Use the production feed builder, but never give the sign tool access
        # to a real signing account when exercising the publisher.
        def isolated(args,**kwargs):
            if str(args[0])==SIGN:
                self.assertEqual(args[1:3],['--account','Touken'])
                args = [SIGN,'--ed-key-file','-',*args[3:]]
                kwargs['input'] = self.key
            else:
                self.assertEqual(args[0],'/usr/bin/swift')
            return subprocess.run(args,**kwargs)
        lib['create'].__globals__['subprocess'] = SimpleNamespace(run=isolated)
        def publish(track,build,prior=None,owner='Example',expected_base=None):
            _,tag,path,notes = self.package(track,build)
            out = Path(tempfile.mkdtemp(dir=self.work))/'appcast.xml'
            spec = dict(track=track,key=self.public,owner=owner)
            previous_build = lib['release_feed'](SIGN,self.work/path,tag,self.work/notes,prior,out,spec)
            self.assertEqual(previous_build,expected_base)
            self.assertEqual(self.verify(out),0)
            return out
        first = publish('stable','168.0.70')
        second = publish('beta','168.0.71',first,expected_base='168.0.70')
        items = XML.parse(second).findall('channel/item')
        self.assertEqual([x.findtext(S+'version') for x in items],['168.0.71','168.0.70'])
        self.assertEqual(items[1].find('enclosure').attrib,
                         XML.parse(first).find('channel/item/enclosure').attrib)
        third = publish('stable','168.0.72',second,expected_base='168.0.71')
        self.assertEqual([x.findtext(S+'version') for x in XML.parse(third).findall('channel/item')],['168.0.72'])
        with self.assertRaisesRegex(ValueError,'所有已发布版本'):
            publish('beta','168.0.70',third)
        with self.assertRaisesRegex(ValueError,'更新目标'):
            publish('beta','168.0.73',third,'Other')
        third.write_bytes(third.read_bytes().replace(b'<title>Touken',b'<title>Changed'))
        with self.assertRaisesRegex(ValueError,'验签失败'):
            publish('beta','168.0.73',third)

    def test_native_channel_selection(self):
        """Select signed items and install a disposable loopback fixture on exit."""
        from http.server import BaseHTTPRequestHandler, HTTPServer
        from threading import Thread
        import runpy
        root = SCRIPT.parents[1]
        sdk = Path(SIGN).resolve().parents[1]
        framework = sdk/'Sparkle.xcframework/macos-arm64_x86_64'
        core = root/'Core' if (root/'Core').exists() else root.parent/'Native'
        bundle = 'local.touken.updatetest.'+secrets.token_hex(10)
        cache = Path.home()/'Library/Caches'/bundle
        prefs = Path.home()/'Library/Preferences'/(bundle+'.plist')
        storage = Path.home()/'Library/HTTPStorages'/bundle
        for path in (cache,prefs,storage):
            self.assertFalse(path.exists() or path.is_symlink())
        def cleanup_probe():
            if cache.is_dir() and not cache.is_symlink():
                shutil.rmtree(cache)
            subprocess.run(['defaults','delete',bundle],stderr=subprocess.DEVNULL)
            # A loopback request creates a separate per-bundle URL session store.
            # Never sweep other probes or remove unexpected content.
            if storage.exists():
                self.assertTrue(storage.is_dir() and not storage.is_symlink())
                files = list(storage.iterdir())
                self.assertTrue(all(p.is_file() and not p.is_symlink() and p.name in
                                    {'httpstorages.sqlite','httpstorages.sqlite-shm','httpstorages.sqlite-wal'}
                                    for p in files))
                for path in files:
                    path.unlink()
                storage.rmdir()
            if prefs.exists():
                self.assertFalse(prefs.is_symlink())
                self.assertEqual(plistlib.loads(prefs.read_bytes()),{})
                prefs.unlink()
        self.addCleanup(cleanup_probe)
        cfg = self.work/'config.plist'
        cfg.write_bytes(plistlib.dumps(dict(Owner='Example', PublicKey=self.public,
                          SigningIdentity='Developer ID Application: Test (AAAAAAAAAA)', Track='stable')))
        pack = runpy.run_path(str(SCRIPT.with_name('sparkle.py')))
        _, info = pack['config'](cfg)
        self.assertIs(info['ToukenFeedPublished'], False)
        self.assertFalse(info['SUEnableAutomaticChecks'])
        cfg.write_bytes(plistlib.dumps(dict(plistlib.loads(cfg.read_bytes()), FeedPublished=True)))
        _, info = pack['config'](cfg)
        self.assertIs(info['ToukenFeedPublished'], True)
        self.assertTrue(info['SUEnableAutomaticChecks'])
        self.assertFalse(info['SUAutomaticallyUpdate'])
        signed_app = os.environ.get('TOUKEN_TEST_SIGNED_APP')
        sign_flags = ['-s', '-']
        rpath = framework
        if signed_app:
            # The re-signed Autoupdate service validates the client's Team ID over XPC.
            # Exercise the actual bundled helpers with two disposable same-team hosts.
            candidate = Path(signed_app).resolve(strict=True)
            identity, expected = pack['config'](Path(os.environ['TOUKEN_UPDATE_CONFIG']))
            self.assertEqual(candidate.name, 'Touken.app')
            subprocess.run(['codesign','--verify','--strict','--deep',candidate],check=True)
            attributes = plistlib.loads((candidate/'Contents/Info.plist').read_bytes())
            self.assertEqual(attributes['CFBundleIdentifier'], BUNDLE)
            self.assertEqual({k: attributes[k] for k in expected}, expected)
            framework = candidate/'Contents/Frameworks'
            for target in (candidate,framework/'Sparkle.framework'):
                report = subprocess.check_output(['codesign','-dvv',target],stderr=subprocess.STDOUT,text=True)
                self.assertIn('Authority='+identity, report.splitlines())
                self.assertIn('Timestamp=', report)
            sign_flags = ['-s',identity,'--options','runtime']
            rpath = '@executable_path/../Frameworks'
        with self.assertRaises(ValueError):
            pack['prepare'](cfg, self.work/'bad-dependency')
        self.assertFalse((self.work/'bad-dependency').exists())
        for bad in [dict(Track='preview'),dict(Owner='owner/other'),dict(SigningIdentity='-'),dict(PublicKey=''),
                    dict(FeedPublished='true'),dict(FeedPublished=1)]:
            fixture = self.work/'invalid.plist'
            fixture.write_bytes(plistlib.dumps({**plistlib.loads(cfg.read_bytes()), **bad}))
            with self.assertRaises(ValueError):
                pack['config'](fixture)
        app = self.work/'Probe.app/Contents'
        binary = app/'MacOS/Probe'
        binary.parent.mkdir(parents=True)
        info.update(CFBundleIdentifier=bundle, CFBundleExecutable='Probe', CFBundleName='Probe',
                    CFBundleVersion='168.0.44', CFBundleShortVersionString='0.168.0', CFBundlePackageType='APPL',
                    NSAppTransportSecurity={'NSAllowsLocalNetworking':True})
        (app/'Info.plist').write_bytes(plistlib.dumps(info))
        if signed_app:
            shutil.copytree(framework/'Sparkle.framework',app/'Frameworks/Sparkle.framework',symlinks=True)
        subprocess.run(['swiftc','-parse-as-library','-module-name','UsageCore','-emit-module','-emit-object',
                        core/'Sources/UsageCore/UpgradeSafety.swift','-o','UsageCore.o'],cwd=self.work,check=True)
        sources = root/'Sources' if (root/'Sources').is_dir() else root
        subprocess.run(['swiftc','-DTOUKEN_SPARKLE','-F',framework,'-I',self.work,sources/'SoftwareUpdates.swift',sources/'AppLanguage.swift',
                        root/'Tests/SoftwareUpdates168.swift','UsageCore.o','-Xlinker','-rpath','-Xlinker',rpath,
                        '-o',binary],cwd=self.work,check=True)
        if signed_app:
            subprocess.run(['codesign','-f',*sign_flags,'--timestamp=none',app.parent],check=True)
        subprocess.run([binary,'startup'],check=True,cwd=self.work,timeout=12)
        stable = self.package('stable', '168.0.45')
        beta = self.package('beta','168.0.46')
        signed = self.generate(*stable,*beta)
        # Bind the signed example to this unique, disposable probe app, never the daily defaults.
        tree = XML.parse(signed)
        tree.find('channel/'+S+'bundleIdentifier').text = bundle
        XML.register_namespace('sparkle', S[1:-1])
        tree.write(signed,encoding='utf-8',xml_declaration=True)
        subprocess.run([SIGN,'--ed-key-file','-','-p',signed],input=self.key,stdout=subprocess.DEVNULL,check=True)
        data = signed.read_bytes()
        newer_stable = self.generate(*self.package('stable','168.0.47'), *beta)
        promoted = XML.parse(newer_stable)
        promoted.find('channel/'+S+'bundleIdentifier').text = bundle
        promoted.write(newer_stable,encoding='utf-8',xml_declaration=True)
        subprocess.run([SIGN,'--ed-key-file','-','-p',newer_stable],input=self.key,stdout=subprocess.DEVNULL,check=True)
        current = self.generate(*self.package())
        latest = XML.parse(current)
        latest.find('channel/'+S+'bundleIdentifier').text = bundle
        latest.write(current,encoding='utf-8',xml_declaration=True)
        subprocess.run([SIGN,'--ed-key-file','-','-p',current],input=self.key,stdout=subprocess.DEVNULL,check=True)
        empty = self.work/'appcast.xml'
        channel = latest.find('channel')
        for item in channel.findall('item'):
            channel.remove(item)
        latest.write(empty,encoding='utf-8',xml_declaration=True)
        subprocess.run([SIGN,'--ed-key-file','-','-p',empty],input=self.key,stdout=subprocess.DEVNULL,check=True)

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_): pass
            def do_GET(self):
                if self.path=='/missing.xml':
                    self.send_error(404)
                    return
                if self.path=='/offline.xml':
                    # Lose connectivity before the server sends any response.
                    self.close_connection=True
                    return
                body = data if self.path=='/appcast.xml' else data.replace(b'<title>Touken',b'<title>Changed')
                if self.path=='/current.xml': body = current.read_bytes()
                if self.path=='/promoted.xml': body = newer_stable.read_bytes()
                if self.path=='/empty.xml': body = empty.read_bytes()
                if self.path=='/install.xml': body = install_xml
                if self.path=='/install.xml.zip': body = package.read_bytes()
                self.send_response(200)
                self.send_header('Content-Type','application/zip' if self.path.endswith('.zip') else 'application/xml')
                self.send_header('Content-Length',str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        with HTTPServer(('127.0.0.1',0),Handler) as server:
            Thread(target=server.serve_forever,daemon=True).start()
            base = 'http://127.0.0.1:'+str(server.server_port)
            try:
                for url in [base+'/missing.xml', base+'/offline.xml']:
                    subprocess.run([binary,url,'stable','retry',base+'/current.xml'],check=True,timeout=17,cwd=self.work)
                subprocess.run([binary,base+'/empty.xml','stable','empty'],check=True,timeout=17,cwd=self.work)
                subprocess.run([binary,base+'/appcast.xml','stable','scheduled'],check=True,timeout=17,cwd=self.work)
                # Probe first-run behavior without setting the user's channel.
                for track, expected in [('beta','168.0.46'),('stable','168.0.45')]:
                    installed = dict(info, ToukenUpdateTrack=track, TokenPreviewChannel=track.title())
                    (app/'Info.plist').write_bytes(plistlib.dumps(installed))
                    subprocess.run(['codesign','-f',*sign_flags,'--timestamp=none',app.parent],check=True)
                    subprocess.run([binary,'startup'],check=True,cwd=self.work,timeout=12)
                    subprocess.run([binary,base+'/appcast.xml','installed',expected],check=True,timeout=17,cwd=self.work)
                    if track=='beta':
                        subprocess.run([binary,base+'/promoted.xml','installed','168.0.47'],check=True,timeout=17,cwd=self.work)
                for channel, result in [('stable','168.0.45'),('beta','168.0.46'),('stable','rejected')]:
                    url = base+('/tampered.xml' if result=='rejected' else '/appcast.xml')
                    subprocess.run([binary,url,channel,result],check=True,timeout=17,cwd=self.work)
                # A real install-on-quit exercise. Neither the fixture ID nor its
                # directories overlap the installed app or the user's preferences.
                import time
                package = self.work/'update.zip'
                new = self.work/'new/Probe.app'
                subprocess.run(['ditto',app.parent,new],check=True)
                (new/'Contents/Info.plist').write_bytes(plistlib.dumps(dict(info,CFBundleVersion='168.0.45')))
                for target in (app.parent, new):
                    subprocess.run(['codesign','-f',*sign_flags,'--timestamp=none',target],check=True)
                    subprocess.run(['codesign','--verify','--deep','--strict',target],check=True)
                subprocess.run(['ditto','-c','-k','--keepParent',new,package],check=True)
                signature = subprocess.check_output([SIGN,'--ed-key-file','-','-p',package],input=self.key)
                channel = tree.find('channel')
                for item in channel.findall('item'):
                    if item.find(S+'channel') is not None: channel.remove(item)
                enclosure = channel.find('item/enclosure')
                enclosure.set('url',base+'/install.xml.zip')
                enclosure.set('length',str(package.stat().st_size))
                enclosure.set(S+'edSignature',signature.decode().strip())
                tree.write(signed,encoding='utf-8',xml_declaration=True)
                subprocess.run([SIGN,'--ed-key-file','-','-p',signed],input=self.key,stdout=subprocess.DEVNULL,check=True)
                install_xml = signed.read_bytes()
                subprocess.run([binary,base+'/install.xml','stable','install'],check=True,timeout=18,cwd=self.work)
                for _ in range(120):
                    if (app/'Info.plist').exists() and plistlib.loads((app/'Info.plist').read_bytes())['CFBundleVersion']=='168.0.45':
                        break
                    time.sleep(0.1)
                else:
                    self.fail('Sparkle did not replace the probe on quit')
                print('PASS signed install-on-quit 168.0.44 to 168.0.45')
            finally:
                server.shutdown()


if __name__ == '__main__':
    unittest.main()

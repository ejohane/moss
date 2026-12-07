#!/usr/bin/env python3
"""Release pipeline checks: real Sparkle signing with disposable keys, tamper
rejection, and static checks of the workflows, bundle layout and Info.plist."""
import base64
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parent.parent
SWIFT = ['swift', '-sdk', subprocess.check_output(['xcrun', '--sdk', 'macosx', '--show-sdk-path'], text=True).strip()]
NS = {'sparkle': 'http://www.andymatuschak.org/xml-namespaces/sparkle'}
SPARKLE_BIN = ROOT / '.build/artifacts/sparkle/Sparkle/bin'


def read(path):
    return (ROOT / path).read_text()


def test_key():
    # Random, disposable test keys; never reads release credentials.
    source = '''
import Foundation
import CryptoKit
let key = Curve25519.Signing.PrivateKey()
let result = ["private": key.rawRepresentation.base64EncodedString(),
              "public": key.publicKey.rawRepresentation.base64EncodedString()]
print(String(data: try JSONSerialization.data(withJSONObject: result), encoding: .utf8)!)
'''
    return json.loads(subprocess.check_output([*SWIFT, '-'], input=source.encode()))


def info_plist(distribution='0', version='0.1.7', build='7'):
    """Run package_app.sh's own Info.plist generator against a scratch bundle."""
    script = read('script/package_app.sh')
    generator = re.search(r"<<'PY'\n(.*?)\nPY\n", script, re.S).group(1)
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        (root / 'Config').mkdir()
        shutil.copy(ROOT / 'Config/sparkle-public-key.txt', root / 'Config')
        (root / 'Moss.app/Contents').mkdir(parents=True)
        subprocess.run(['python3', '-', 'Moss.app', version, build, distribution],
                       input=generator.encode(), cwd=root, check=True, capture_output=True)
        with (root / 'Moss.app/Contents/Info.plist').open('rb') as source:
            return plistlib.load(source)


@unittest.skipUnless((SPARKLE_BIN / 'sign_update').exists(), 'run `swift package resolve` first')
class UpdateSigningTests(unittest.TestCase):
    def test_signed_feed_and_tamper_rejection(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for subdirectory in ('script', 'Config', 'dist/Moss.app/Contents', '.build/artifacts/sparkle'):
                (root / subdirectory).mkdir(parents=True)
            for name in ('create_appcast.py', 'verify_update.swift'):
                shutil.copy(ROOT / 'script' / name, root / 'script' / name)
            (root / '.build/artifacts/sparkle/Sparkle').symlink_to(ROOT / '.build/artifacts/sparkle/Sparkle')
            key = test_key()
            public = root / 'Config/sparkle-public-key.txt'
            public.write_text(key['public'])
            with (root / 'dist/Moss.app/Contents/Info.plist').open('wb') as output:
                plistlib.dump({'CFBundleShortVersionString': '0.1.42', 'CFBundleVersion': '42'}, output)
            archive = root / 'dist/Moss.zip'
            archive.write_bytes(b'disposable update archive fixture')
            env = dict(os.environ, MOSS_SPARKLE_PRIVATE_KEY=key['private'])
            subprocess.run(['python3', str(root / 'script/create_appcast.py')], env=env, check=True, capture_output=True)
            feed = ET.parse(root / 'dist/appcast.xml')
            self.assertEqual(feed.find('./channel/title').text, 'Moss Updates')
            item = feed.find('./channel/item')
            self.assertEqual(item.find('sparkle:version', NS).text, '42')
            self.assertEqual(item.find('sparkle:shortVersionString', NS).text, '0.1.42')
            enclosure = item.find('enclosure')
            self.assertEqual(int(enclosure.get('length')), archive.stat().st_size)
            self.assertEqual(enclosure.get('url'), 'https://github.com/ejohane/moss/releases/download/v0.1.42/Moss.zip')
            signature = enclosure.get(f"{{{NS['sparkle']}}}edSignature")
            command = [*SWIFT, str(root / 'script/verify_update.swift'), str(archive), str(public), signature]
            self.assertEqual(subprocess.run(command, capture_output=True).returncode, 0)
            archive.write_bytes(b'tampered update archive fixture!!')
            self.assertNotEqual(subprocess.run(command, capture_output=True).returncode, 0)
            # A valid signature from the wrong CI key must also fail publication.
            env['MOSS_SPARKLE_PRIVATE_KEY'] = test_key()['private']
            archive.write_bytes(b'disposable update archive fixture')
            result = subprocess.run(['python3', str(root / 'script/create_appcast.py')], env=env, capture_output=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(b'does not match the public key', result.stderr)


class BundleTests(unittest.TestCase):
    def test_info_plist(self):
        plist = info_plist()
        self.assertEqual(plist['CFBundleExecutable'], 'Moss')
        self.assertEqual(plist['CFBundleIdentifier'], 'com.erikjohansson.Moss')
        self.assertEqual(plist['CFBundleIconFile'], 'Moss')
        self.assertEqual(plist['LSMinimumSystemVersion'], '14.0')
        self.assertIs(plist['LSUIElement'], False)
        self.assertIn('calendar', plist['NSCalendarsFullAccessUsageDescription'])
        self.assertIn('NSCalendarsUsageDescription', plist)
        self.assertEqual(plist['SUFeedURL'], 'https://github.com/ejohane/moss/releases/latest/download/appcast.xml')
        self.assertEqual(plist['SUPublicEDKey'], read('Config/sparkle-public-key.txt').strip())
        self.assertIs(plist['SUAutomaticallyUpdate'], False)
        self.assertIs(plist['SUEnableSystemProfiling'], False)
        self.assertIn('net.daringfireball.markdown', plist['CFBundleDocumentTypes'][0]['LSItemContentTypes'])
        self.assertIs(plist['MossUpdatesEnabled'], False)
        self.assertIs(info_plist(distribution='1')['MossUpdatesEnabled'], True)

    def test_version_scheme_is_enforced(self):
        with self.assertRaises(subprocess.CalledProcessError):
            info_plist(version='1.0')
        with self.assertRaises(subprocess.CalledProcessError):
            info_plist(build='abc')

    def test_public_key_is_ed25519(self):
        key = base64.b64decode(read('Config/sparkle-public-key.txt').strip(), validate=True)
        self.assertEqual(len(key), 32)
        self.assertNotEqual(read('Config/sparkle-public-key.txt').strip(), 'F18SQmlnpDaWa+Is5VU26AwPEGOG8qj9B+ckizDCsYA=',
                            'Moss must not reuse Jot\'s update key')

    def test_entitlements(self):
        with (ROOT / 'Config/Moss.entitlements').open('rb') as source:
            entitlements = plistlib.load(source)
        self.assertIs(entitlements['com.apple.security.personal-information.calendars'], True)
        self.assertIs(entitlements['com.apple.security.network.client'], True)
        self.assertNotIn('com.apple.security.app-sandbox', entitlements)

    def test_layout_and_signing_order(self):
        script = read('script/package_app.sh')
        self.assertIn('"$app/Contents/MacOS/Moss"', script)
        self.assertIn('"$app/Contents/Helpers/moss"', script)
        self.assertNotIn('MacOS/moss', script, 'the CLI collides with Moss on case-insensitive volumes')
        self.assertIn('Contents/Resources/Fonts', script)
        self.assertTrue((ROOT / 'Resources/AppIcon/Moss.icns').is_file())
        self.assertTrue(list((ROOT / 'Resources/Fonts').glob('*.ttf')))
        helper = script.index('codesign "${sign_args[@]}" --identifier com.erikjohansson.Moss.cli')
        framework = script.index('codesign "${sign_args[@]}" "$framework"')
        app = script.index('--entitlements Config/Moss.entitlements "$app"')
        self.assertLess(helper, framework)
        self.assertLess(framework, app)
        self.assertIn('--options runtime --timestamp', script)
        self.assertNotRegex(script, r'codesign [^\n]*--deep[^\n]*--sign')

    def test_updater_honours_distribution_flag(self):
        source = read('Sources/MossApp/Updates/Updater.swift')
        self.assertIn('"MossUpdatesEnabled"', source)
        self.assertIn('SPUStandardUpdaterController', source)


class WorkflowTests(unittest.TestCase):
    def test_release_workflow(self):
        workflow = read('.github/workflows/release.yml')
        self.assertRegex(workflow, r'push:\n    branches: \[main\]')
        self.assertIn('runs-on: macos-26', workflow)
        self.assertIn('MOSS_VERSION: 0.1.${{ github.run_number }}', workflow)
        self.assertIn('MOSS_BUILD: ${{ github.run_number }}', workflow)
        self.assertIn('cancel-in-progress: false', workflow)
        for secret in ('LATTICE_MACOS_CODESIGN_CERTIFICATE_BASE64', 'LATTICE_MACOS_CODESIGN_CERTIFICATE_PASSWORD',
                       'LATTICE_CODESIGN_IDENTITY', 'LATTICE_NOTARY_KEY_ID', 'LATTICE_NOTARY_ISSUER_ID',
                       'LATTICE_NOTARY_PRIVATE_KEY', 'MOSS_SPARKLE_PRIVATE_KEY'):
            self.assertIn(f'secrets.{secret}', workflow)
        steps = ['swift test', 'python3 script/test_release.py', 'Import Developer ID certificate',
                 './script/package_app.sh', './script/notarize_app.sh', 'pgrep -x Moss',
                 'python3 script/create_appcast.py', 'gh release create', 'Remove signing keychain']
        positions = [workflow.index(step) for step in steps]
        self.assertEqual(positions, sorted(positions))
        for binary in ('Contents/MacOS/Moss', 'Contents/Helpers/moss'):
            self.assertIn(f'lipo dist/Moss.app/{binary} -verify_arch arm64 x86_64', workflow)
        self.assertIn('[[ "$current_main" == "$GITHUB_SHA" ]]', workflow)
        self.assertIn('dist/Moss.zip dist/Moss.zip.sha256 dist/appcast.xml', workflow)
        self.assertIn('--latest', workflow)
        self.assertNotIn('npm', workflow)

    def test_ci_workflow(self):
        workflow = read('.github/workflows/ci.yml')
        self.assertIn('pull_request:', workflow)
        self.assertIn('runs-on: macos-26', workflow)
        for step in ('swift build', 'swift test', 'python3 script/test_release.py', "jot \"hello\"",
                     'today --json', 'bash -n script/*.sh', "MOSS_UNIVERSAL: '1'", 'pgrep -x Moss'):
            self.assertIn(step, workflow)
        self.assertNotIn('secrets.', workflow)

    def test_feed_and_installer_names(self):
        appcast = read('script/create_appcast.py')
        self.assertIn('MOSS_SPARKLE_PRIVATE_KEY', appcast)
        self.assertNotIn('jot', appcast.lower())
        installer = read('script/install.sh')
        self.assertIn('repo=https://github.com/ejohane/moss', installer)
        self.assertIn('identifier "com.erikjohansson.Moss" and certificate leaf[subject.OU] = "TRA7965NM5"', installer)
        self.assertIn('Contents/Helpers/moss', installer)
        self.assertIn('MOSS_INSTALL_DIR', installer)
        notarize = read('script/notarize_app.sh')
        self.assertIn('shasum -a 256 Moss.zip > Moss.zip.sha256', notarize)
        self.assertIn('ditto -c -k --norsrc --keepParent dist/Moss.app dist/Moss.zip', notarize)

    def test_script_syntax(self):
        for script in sorted((ROOT / 'script').glob('*.sh')):
            shell = 'sh' if script.name == 'install.sh' else 'bash'
            result = subprocess.run([shell, '-n', str(script)], capture_output=True)
            self.assertEqual(result.returncode, 0, f'{script.name}: {result.stderr.decode()}')
            self.assertTrue(os.access(script, os.X_OK), f'{script.name} is not executable')
        for script in sorted((ROOT / 'script').glob('*.py')):
            compile(script.read_text(), str(script), 'exec')


if __name__ == '__main__':
    unittest.main()

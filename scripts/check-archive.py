#!/usr/bin/env python3
"""Checks an app before it goes to Apple: an .xcarchive or a .app.

    python3 scripts/check-archive.py [--store] <release|testflight|test> <archive or app> [<version> <build>]

release   asks the official server
testflight, test
          ask the one in TEST_SERVER, which is never printed (docs/release.md)
--store   it has to be signed for the App Store. Without it a missing or another signature is only said

What the app may hold comes from this repository: Config/, PetalBook/PrivacyInfo.xcprivacy and PetalBook/InfoPlist.xcstrings.
Everything that is wrong is said, not only the first thing. It changes nothing.
"""
import json
import os
import plistlib
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
# Written here as well as in build/server.json and Config/Base.xcconfig: whoever changes the server changes it here too.
OFFICIAL = 'https://web.petalbook.app'
BUNDLE = 'app.petalbook.ios'
# What a build has to be, on purpose apart from Config/: a change there stops here until it is made here too.
# `spaces`: the engine keeps spaces on the device (ENGINE_WRITES).
EXPECTED = {
    'release': {'name': 'PetalBook', 'spaces': 'NO'},
    'testflight': {'name': 'PetalBook', 'spaces': 'YES'},
    'test': {'name': 'PetalBook Test', 'spaces': 'YES'},
}
# What the app may ask of the system. No App Group (com.apple.security.application-groups) and no push (aps-environment) yet.
RIGHTS = {'com.apple.developer.applesignin': 'Sign in with Apple', 'com.apple.developer.associated-domains': 'associated domains'}
# Names that are in a Debug build alone: the inspectable web view, the menu of the icon and the drivers of tests.
DEBUG_MARKS = [b'setInspectable:', b'DebugActions', b'DebugDriver', b'DebugEdgeTouch', b'PBUploadPassword', b'PBDevOrigin']
DEBUG_KEYS = ['PBDevOrigin', 'NSAppTransportSecurity', 'NSLocalNetworkUsageDescription']
# In every signature, whatever the app asks for.
SIGNERS_OWN = {'application-identifier', 'com.apple.developer.team-identifier', 'get-task-allow', 'beta-reports-active', 'keychain-access-groups'}

problems = []


def ok(text):
    print(f'ok: {text}')


def wrong(text):
    problems.append(text)
    print(f'WRONG: {text}')


def expect(good, right, bad):
    ok(right) if good else wrong(bad)


def stop(text):
    sys.exit(f'error: {text}')


def plist(path):
    with open(path, 'rb') as file:
        return plistlib.load(file)


def run(*command):
    return subprocess.run(command, capture_output=True)


def check_info(app, info, kind, given):
    version, build = info.get('CFBundleShortVersionString', ''), info.get('CFBundleVersion', '')
    if given:
        expect([version, build] == given, f'version {version}, build {build}', f'it is version {version}, build {build}, not {given[0]}, {given[1]}')
    else:
        good = re.fullmatch(r'\d+(\.\d+){0,2}', version) and re.fullmatch(r'\d+(\.\d+){0,2}', build) and len(build) <= 18
        expect(good, f'version {version}, build {build}', f'Apple takes no version {version!r}, build {build!r}')
    expect(info.get('CFBundleIdentifier') == BUNDLE, f'identifier {BUNDLE}', f'the identifier is not {BUNDLE}')
    name = EXPECTED[kind]['name']
    expect(info.get('CFBundleDisplayName') == name, f'named {name}', f'it is named {info.get("CFBundleDisplayName")!r}, not {name!r}: another configuration')
    expect(info.get('ITSAppUsesNonExemptEncryption') is False, 'says that it uses no encryption of its own', 'it does not say whether it uses encryption of its own')
    expect(info.get('CFBundleSupportedPlatforms') == ['iPhoneOS'], 'for devices', 'it is made for the simulator')

    for key, value in [('PBEngineWrites', EXPECTED[kind]['spaces']), ('PBInterfaceUpdates', 'NO')]:
        expect(info.get(key) == value, f'{key} is {value}', f'{key} is {info.get(key)!r}, and a {kind} build has {value!r}')

    modes = plist(ROOT / 'Config' / 'Info-Release.plist').get('UIBackgroundModes', [])
    has = info.get('UIBackgroundModes', [])
    expect(sorted(has) == sorted(modes), f'background modes: {", ".join(has) or "none"}', f'background modes are {has}, and Config/Info-Release.plist has {modes}')


def check_icon(app, info):
    name = info.get('CFBundleIcons', {}).get('CFBundlePrimaryIcon', {}).get('CFBundleIconName')
    images = []
    if name and (app / 'Assets.car').is_file():
        said = run('xcrun', 'assetutil', '--info', str(app / 'Assets.car'))
        images = json.loads(said.stdout) if said.returncode == 0 else []
    large = [i for i in images if i.get('AssetType') == 'Icon Image' and i.get('Name') == name and i.get('PixelWidth') == 1024]
    expect(large, f'icon {name}, 1024 pixels', 'there is no icon of 1024 pixels')


def check_texts(app, info):
    catalog = json.loads((ROOT / 'PetalBook' / 'InfoPlist.xcstrings').read_text())
    wanted = catalog['strings']
    asked = {key for key in info if key.endswith('UsageDescription')} - set(DEBUG_KEYS)
    expect(asked == set(wanted), f'texts for permissions: {", ".join(sorted(asked))}',
           f'texts for permissions differ from InfoPlist.xcstrings: {", ".join(sorted(asked ^ set(wanted)))}')
    expect(all(str(info[key]).strip() for key in asked), 'no text for a permission is empty', 'a text for a permission is empty')
    for language in sorted({language for text in wanted.values() for language in text['localizations']} - {catalog['sourceLanguage']}):
        file = app / f'{language}.lproj' / 'InfoPlist.strings'
        texts = plist(file) if file.is_file() else {}
        expect(all(texts.get(key) for key in wanted), f'the same in {language}', f'texts for permissions are missing in {language}')


def check_privacy(app):
    file = app / 'PrivacyInfo.xcprivacy'
    if not file.is_file():
        return wrong('there is no privacy manifest')
    manifest = plist(file)
    expect(manifest == plist(ROOT / 'PetalBook' / 'PrivacyInfo.xcprivacy'), 'privacy manifest, as in the repository', 'the privacy manifest is not the one of the repository')
    expect(manifest.get('NSPrivacyTracking') is False, 'declares no tracking', 'the privacy manifest declares tracking')
    kinds = [d['NSPrivacyCollectedDataType'].replace('NSPrivacyCollectedDataType', '') for d in manifest.get('NSPrivacyCollectedDataTypes', [])]
    print(f'note: it declares {", ".join(kinds)}: the answers in App Store Connect have to say the same')


def check_debug(app, info, binary):
    keys = [key for key in DEBUG_KEYS if key in info]
    expect(not keys, 'nothing of a development build in Info.plist', f'Info.plist has {", ".join(keys)}: this is a development build')
    marks = [mark.decode() for mark in DEBUG_MARKS if mark in binary]
    expect(not marks, 'no inspectable web view, no menus or drivers of tests', f'the app holds {", ".join(marks)}: this is a development build')
    extra = [str(p.relative_to(app)) for p in app.rglob('*') if p.name.endswith(('.debug.dylib', '.xctest')) or p.name == '__preview.dylib']
    expect(not extra, 'no parts of a development build', f'it holds {", ".join(extra)}: this is a development build')


def check_server(app, kind, server, binary):
    # scripts/server-origin.sh compiles one address in, as a string of its own.
    origins = set(re.findall(rb'(?<![ -~])(https?://[A-Za-z0-9.:-]+)(?=\0)', binary))
    if len(server) < 16 and not origins:
        print('note: the address is too short to be found in the app; its signature has to name it')
    else:
        said = 'the official server' if server == OFFICIAL else 'the test server that was given'
        expect(origins == {server.encode()}, f'asks {said}, and no other', f'it does not ask {said} alone (the address is not shown)')
    if not (app / 'vendor-web' / 'index.html').is_file():
        return wrong('it holds no interface')
    ok('holds the interface')
    # Of Core's web/src/lib/officialDefaults.ts, which only VITE_PETALBOOK_OFFICIAL=1 compiles in.
    official = any(b'petalbook.app/docs/content-rules/' in p.read_bytes() for p in (app / 'vendor-web').rglob('*.js'))
    if kind != 'release':
        expect(not official, 'the interface has no defaults of the official server', 'the interface was built for the official server (VITE_PETALBOOK_OFFICIAL=1)')
    else:
        print('ok: the interface has the defaults of the official server' if official else
              'note: the interface has no defaults of the official server: its Core is older than cda91c67, or VITE_PETALBOOK_OFFICIAL=1 was not set')


def check_signature(app, server, store):
    host = re.sub(r':\d+$', '', server[len('https://'):])
    wanted = plist(ROOT / 'Config' / 'PetalBook.entitlements')
    wanted = json.loads(json.dumps(wanted).replace('$(SERVER_HOST)', host).replace('$(PRODUCT_BUNDLE_IDENTIFIER)', BUNDLE))
    expect(set(wanted) == set(RIGHTS), 'Config/PetalBook.entitlements asks for ' + ' and '.join(RIGHTS.values()) + ', and for nothing else',
           f'Config/PetalBook.entitlements and RIGHTS in this script differ: {", ".join(sorted(set(wanted) ^ set(RIGHTS)))}')

    said = run('codesign', '-dvv', str(app))
    if said.returncode != 0:
        return wrong('it is not signed') if store else print('note: it is not signed, so what it asks of the system was not checked')
    text = said.stderr.decode()
    distribution = '\nAuthority=Apple Distribution: ' in text
    if store:
        expect(distribution, 'signed for distribution', 'it is not signed for distribution')
    else:
        print('note: signed ' + ('for distribution' if distribution else "in nobody's name (ad hoc)" if 'Signature=adhoc' in text else 'for development'))
    expect(run('codesign', '--verify', '--strict', str(app)).returncode == 0, 'the signature is whole', 'the signature is broken')
    rights = run('codesign', '-d', '--entitlements', '-', '--xml', str(app)).stdout
    rights = plistlib.loads(rights) if rights else {}
    for key, value in wanted.items():
        name = RIGHTS.get(key, key)
        has = rights.get(key)
        expect(has == value, f'signed for {name}', f'the signature lacks {name}, or has another value (not shown)')
    more = sorted(set(rights) - set(RIGHTS) - SIGNERS_OWN)
    expect(not more, 'signed for nothing else', f'the signature asks for more than this version may: {", ".join(more)}')
    if store:
        expect(not rights.get('get-task-allow'), 'no debugger can be attached', 'it is signed for development (get-task-allow)')


def check_extensions(app, info):
    for part in sorted(app.glob('PlugIns/*.appex')) + sorted(app.glob('Extensions/*.appex')):
        own = plist(part / 'Info.plist')
        same = all(own.get(key) == info.get(key) for key in ('CFBundleShortVersionString', 'CFBundleVersion'))
        expect(same and own.get('CFBundleIdentifier', '').startswith(BUNDLE + '.'), f'extension {part.name}: same version', f'extension {part.name}: another version, or an identifier that is not under {BUNDLE}')
        print(f'note: what {part.name} asks of the system is not checked')


def main():
    args = sys.argv[1:]
    store = args[:1] == ['--store']
    args = args[store:]
    if len(args) not in (2, 4) or args[0] not in EXPECTED:
        stop(__doc__)
    kind, given = args[0], args[2:]
    server = OFFICIAL if kind == 'release' else os.environ.get('TEST_SERVER', '')
    if not re.fullmatch(r'https://[a-z0-9.-]+(:\d+)?', server):
        stop('TEST_SERVER has to be the address of the test server: https, in small letters, without a path' if server else 'TEST_SERVER is missing: the address of the test server')
    app = Path(args[1])
    if app.suffix == '.xcarchive':
        app = app / 'Products' / 'Applications' / 'PetalBook.app'
    if not (app / 'Info.plist').is_file():
        stop(f'there is no app at {app}')
    info = plist(app / 'Info.plist')
    # A Debug build has its code in a library beside the program.
    binary = b'\0'.join(p.read_bytes() for p in [app / 'PetalBook', *app.glob('*.dylib')])

    check_info(app, info, kind, given)
    check_icon(app, info)
    check_texts(app, info)
    check_privacy(app)
    check_debug(app, info, binary)
    check_server(app, kind, server, binary)
    check_extensions(app, info)
    check_signature(app, server, store)
    if problems:
        sys.exit(f'error: {len(problems)} thing(s) wrong with this {kind} build')
    print(f'This {kind} build passes')


if __name__ == '__main__':
    main()

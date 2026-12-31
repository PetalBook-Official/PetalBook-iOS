#!/usr/bin/env python3
"""Checks an app before it goes to Apple: an .xcarchive or a .app.

    python3 scripts/check-archive.py [--store] <release|testflight|test> <archive or app> [<version> <build>]

release   asks the official server
testflight, test
          ask the one in TEST_SERVER, which is never printed (docs/release.md)
--store   it has to be signed for the App Store. Without it a missing or another signature is only said

What the app may hold comes from this repository: Config/, PetalBook/PrivacyInfo.xcprivacy and PetalBook/InfoPlist.xcstrings.
What the app and its extension for notices may ask of the system, and which keychain group each has, is written here.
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
# The one extension: it puts into a pushed notice who and what, which were sealed for this device.
EXTENSION = 'app.petalbook.ios.push'
EXTENSION_PATH = 'PlugIns/PetalBookNotices.appex'
EXTENSION_POINT = 'com.apple.usernotifications.service'
# The keychain group of the keys for notices: all that the extension may read. The app's own group, named as the app, holds the
# sign-in. It stands first, as an item that names no group goes to the first.
PUSH_GROUP = 'app.petalbook.push'
# Comes before a group in a signature and in Info.plist: the team's prefix, or nothing where no team signed.
PREFIX = r'([A-Z0-9]+\.)?'
# Of the engine, which only the app has: a Go program or library has both.
ENGINE_MARKS = [b'runtime.goexit', b'petalbook.app/core']
# What a build has to be, on purpose apart from Config/: a change there stops here until it is made here too.
# `spaces`: the engine keeps spaces on the device (ENGINE_WRITES).
EXPECTED = {
    'release': {'name': 'PetalBook', 'spaces': 'NO'},
    'testflight': {'name': 'PetalBook', 'spaces': 'YES'},
    'test': {'name': 'PetalBook Test', 'spaces': 'YES'},
}
# What the app may ask of the system. No App Group (com.apple.security.application-groups).
RIGHTS = {'com.apple.developer.applesignin': 'Sign in with Apple', 'com.apple.developer.associated-domains': 'associated domains',
          'aps-environment': 'push', 'keychain-access-groups': 'keychain groups'}
# Names that are in a Debug build alone: the inspectable web view, the menu of the icon and the drivers of tests.
DEBUG_MARKS = [b'setInspectable:', b'DebugActions', b'DebugDriver', b'DebugEdgeTouch', b'PBUploadPassword', b'PBDevOrigin']
DEBUG_KEYS = ['PBDevOrigin', 'NSAppTransportSecurity', 'NSLocalNetworkUsageDescription']
# In every signature, whatever the app asks for.
SIGNERS_OWN = {'application-identifier', 'com.apple.developer.team-identifier', 'get-task-allow', 'beta-reports-active'}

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


# A statement to Apple that the owner alone makes, for each upload, in App Store Connect (docs/release.md).
def check_encryption(info, whose):
    expect('ITSAppUsesNonExemptEncryption' not in info, f"{whose}: leaves Apple's question about encryption to the owner",
           f"the {whose} answers Apple's question about encryption (ITSAppUsesNonExemptEncryption), which the owner answers")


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
    check_encryption(info, 'app')
    expect(info.get('CFBundleSupportedPlatforms') == ['iPhoneOS'], 'for devices', 'it is made for the simulator')

    for key, value in [('PBEngineWrites', EXPECTED[kind]['spaces']), ('PBInterfaceUpdates', 'NO')]:
        expect(info.get(key) == value, f'{key} is {value}', f'{key} is {info.get(key)!r}, and a {kind} build has {value!r}')

    modes = plist(ROOT / 'Config' / 'Info-Release.plist').get('UIBackgroundModes', [])
    has = info.get('UIBackgroundModes', [])
    expect(sorted(has) == sorted(modes), f'background modes: {", ".join(has) or "none"}', f'background modes are {has}, and Config/Info-Release.plist has {modes}')
    expect('remote-notification' in has, 'hears the silent notices', 'the background mode remote-notification is missing')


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
    if kind == 'test':
        expect(not official, 'the interface has no defaults of the official server', 'the interface was built for the official server (VITE_PETALBOOK_OFFICIAL=1)')
    else:
        print('ok: the interface has the defaults of the official server' if official else
              'note: the interface has no defaults of the official server: its Core is older than cda91c67, or VITE_PETALBOOK_OFFICIAL=1 was not set')


def rights_of(code):
    said = run('codesign', '-d', '--entitlements', '-', '--xml', str(code)).stdout
    return plistlib.loads(said) if said else {}


def check_code(code, what, store):
    said = run('codesign', '-dvv', str(code))
    if said.returncode != 0:
        wrong(f'{what} is not signed')
        return None
    text = said.stderr.decode()
    distribution = '\nAuthority=Apple Distribution: ' in text
    if store:
        expect(distribution, f'{what} is signed for distribution', f'{what} is not signed for distribution')
    else:
        print(f'note: {what} is signed ' + ('for distribution' if distribution else "in nobody's name (ad hoc)" if 'Signature=adhoc' in text else 'for development'))
    expect(run('codesign', '--verify', '--strict', str(code)).returncode == 0, f'the signature of {what} is whole', f'the signature of {what} is broken')
    rights = rights_of(code)
    if store:
        expect(not rights.get('get-task-allow'), f'no debugger can be attached to {what}', f'{what} is signed for development (get-task-allow)')
    return rights


def check_prefix(rights, identifier, what, store):
    """The prefix of the team in a signature: by its application identifier, or else by its first keychain group."""
    named = rights.get('application-identifier')
    if named is not None:
        found = re.fullmatch(PREFIX + re.escape(identifier), str(named))
        expect(found, f'{what} is signed as {identifier}', f'{what} is signed with another application identifier than {identifier} (not shown)')
    else:
        expect(not store, f'{what} is signed without an application identifier', f'the signature of {what} names no application identifier')
        groups = rights.get('keychain-access-groups') or ['']
        found = re.fullmatch(PREFIX + re.escape(BUNDLE), str(groups[0]))
    return (found[1] or '') if found else ''


def check_signature(app, server, store, kind, info):
    host = re.sub(r':\d+$', '', server[len('https://'):])
    wanted = plist(ROOT / 'Config' / 'PetalBook.entitlements')
    expect(set(wanted) == set(RIGHTS), 'Config/PetalBook.entitlements asks for ' + ', '.join(RIGHTS.values()) + ', and for nothing else',
           f'Config/PetalBook.entitlements and RIGHTS in this script differ: {", ".join(sorted(set(wanted) ^ set(RIGHTS)))}')
    wanted = json.loads(json.dumps(wanted).replace('$(SERVER_HOST)', host).replace('$(PRODUCT_BUNDLE_IDENTIFIER)', BUNDLE))
    part = app / EXTENSION_PATH
    own = plist(part / 'Info.plist') if (part / 'Info.plist').is_file() else {}
    groups_said = [str(info.get('PBPushGroup')), str(own.get('PBPushGroup'))]

    if run('codesign', '-dvv', str(app)).returncode != 0:
        expect(re.fullmatch(PREFIX + re.escape(PUSH_GROUP), groups_said[0]) and groups_said[0] == groups_said[1],
               'PBPushGroup is the group for notices, in the app and in its extension', 'PBPushGroup is not the group for notices, or not the same in the app and in its extension')
        return wrong('it is not signed') if store else print('note: it is not signed, so what it asks of the system was not checked')
    rights = check_code(app, 'the app', store)
    prefix = check_prefix(rights, BUNDLE, 'the app', store)
    if store:
        expect(prefix, "the keychain groups have the team's prefix", "the keychain groups lack the team's prefix")
    for key in ('com.apple.developer.applesignin', 'com.apple.developer.associated-domains'):
        name = RIGHTS[key]
        expect(key in wanted and rights.get(key) == wanted[key], f'signed for {name}', f'the signature lacks {name}, or has another value (not shown)')
    # A signature for development gets Apple's other service, whatever the configuration says.
    development = not store and (kind == 'test' or bool(rights.get('get-task-allow')))
    service = rights.get('aps-environment')
    expect(service in (['production', 'development'] if development else ['production']), f'signed for push: {service}',
           'aps-environment is not ' + ('production or development' if development else 'production'))
    expect(rights.get('keychain-access-groups') == [prefix + BUNDLE, prefix + PUSH_GROUP], 'keychain groups: its own first, then the one for notices',
           'the keychain groups of the app are not its own first, then the one for notices, and no other (not shown)')
    more = sorted(set(rights) - set(RIGHTS) - SIGNERS_OWN)
    expect(not more, 'signed for nothing else', f'the signature asks for more than this version may: {", ".join(more)}')
    expect(groups_said == [prefix + PUSH_GROUP] * 2, 'PBPushGroup is the group for notices, in the app and in its extension',
           'PBPushGroup is not the group for notices, in the app or in its extension (not shown)')

    if not part.is_dir():
        return
    rights = check_code(part, 'the extension', store)
    if rights is None:
        return
    check_prefix(rights, EXTENSION, 'the extension', store)
    groups = rights.get('keychain-access-groups')
    expect(prefix + BUNDLE not in (groups or []), "the extension has no right to the app's own keychain group", "the extension may read the app's own keychain group")
    expect(groups == [prefix + PUSH_GROUP], 'the extension has the keychain group for notices alone', 'the extension does not have the keychain group for notices alone (not shown)')
    more = sorted(set(rights) - {'keychain-access-groups'} - SIGNERS_OWN)
    expect(not more, 'the extension is signed for nothing else', f'the extension asks for more than it may: {", ".join(more)}')


def check_extension(app, info, server):
    found = sorted(str(p.relative_to(app)) for p in app.rglob('*.appex'))
    expect(found == [EXTENSION_PATH], f'one extension: {EXTENSION_PATH}', f'it has to hold exactly one extension, {EXTENSION_PATH}, and holds {", ".join(found) or "none"}')
    part = app / EXTENSION_PATH
    if not (part / 'Info.plist').is_file():
        return b''
    own = plist(part / 'Info.plist')
    expect(own.get('CFBundleIdentifier') == EXTENSION, f'extension: identifier {EXTENSION}', f'the identifier of the extension is not {EXTENSION}')
    same = all(own.get(key) == info.get(key) for key in ('CFBundleShortVersionString', 'CFBundleVersion'))
    expect(same, 'extension: the version and build number of the app', 'the extension has another version or build number than the app')
    expect(own.get('CFBundleSupportedPlatforms') == ['iPhoneOS'], 'extension: for devices', 'the extension is made for the simulator')
    check_encryption(own, 'extension')
    point = own.get('NSExtension', {}).get('NSExtensionPointIdentifier')
    expect(point == EXTENSION_POINT, f'extension: {EXTENSION_POINT}', f'the point of the extension is not {EXTENSION_POINT}')

    files = [p for p in part.rglob('*') if p.is_file()]
    held = b'\0'.join(p.read_bytes() for p in files)
    program = part / str(own.get('CFBundleExecutable', ''))
    code = b'\0'.join(p.read_bytes() for p in files if p == program or p.suffix == '.dylib' or p.parent.suffix == '.framework')
    engine = any(mark in held for mark in ENGINE_MARKS) or any('PetalBookEngine' in str(p) for p in part.rglob('*'))
    expect(not engine, 'extension: holds no engine', 'the extension holds the engine')
    web = any('vendor-web' in p.relative_to(part).parts for p in part.rglob('*')) or any(p.suffix in ('.html', '.js') for p in files)
    expect(not web, 'extension: holds no interface', 'the extension holds the interface (vendor-web)')
    hosts = [re.sub(r':\d+$', '', address[len('https://'):]).encode() for address in (server, OFFICIAL)]
    address = any(host in held for host in hosts) or re.search(rb'(?<![ -~])https?://[A-Za-z0-9.:-]+(?=\0)', code)
    expect(not address, 'extension: holds no server address', 'the extension holds the address of a server (not shown)')
    return code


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
    check_server(app, kind, server, binary)
    notices = check_extension(app, info, server)
    check_debug(app, info, binary + b'\0' + notices)
    check_signature(app, server, store, kind, info)
    if problems:
        sys.exit(f'error: {len(problems)} thing(s) wrong with this {kind} build')
    print(f'This {kind} build passes')


if __name__ == '__main__':
    main()

#!/usr/bin/env python3
"""Build and verify explicit macOS distribution profiles (safe default: App Store)."""
import argparse
import base64
import json
import os
from pathlib import Path
import plistlib
import re
import tempfile
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
METADATA = 'CrispDistribution.json'
MINIMUM_MACOS = '13.0'
ENTITLEMENTS = {'appstore': 'Runner/Release.entitlements',
                'github': 'Runner/Direct.entitlements'}


def defines(encoded):
    values = {}
    for item in encoded.split(','):
        if item:
            key, separator, value = base64.b64decode(item, validate=True).decode().partition('=')
            if separator:
                values[key] = value
    return values


def validate(profile, values):
    if profile not in ENTITLEMENTS:
        raise ValueError(f'Unknown macOS distribution profile: {profile}')
    if values.get('CRISP_DISTRIBUTION', 'appstore') != profile:
        raise ValueError('Native and Dart distribution profiles disagree; use tool/macos_distribution.py build')
    fuse = values.get('CRISP_ENABLE_FUSE', 'false')
    if fuse not in ('true', 'false'):
        raise ValueError('CRISP_ENABLE_FUSE must be true or false')
    if profile == 'appstore' and fuse == 'true':
        raise ValueError('App Store builds exclude FUSE; use build --profile github --fuse for the optional helper')
    return fuse == 'true'


def stage(profile, output, encoded):
    enabled = validate(profile, defines(encoded))
    output.mkdir(parents=True, exist_ok=True)
    (output / METADATA).write_text(json.dumps({'profile': profile, 'fuse': enabled}, indent=2) + '\n')
    return enabled


def app_profile(app):
    file = app / 'Contents/Resources' / METADATA
    profile = json.loads(file.read_text())['profile'] if file.exists() else 'appstore'
    if profile not in ENTITLEMENTS:
        raise ValueError('Unknown recorded distribution profile')
    return profile


def check_entitlements(profile, entitlements):
    if profile not in ENTITLEMENTS:
        raise ValueError('Unknown macOS distribution profile')
    # A shipping direct host must not be debugger-attachable either.
    for key in ('get-task-allow', 'com.apple.security.get-task-allow'):
        if entitlements.get(key):
            raise ValueError(f'Unexpected distribution signing capability: {key}')
    sandbox = entitlements.get('com.apple.security.app-sandbox', False)
    if profile == 'appstore' and sandbox is not True:
        raise ValueError('App Store app must be sandboxed')
    if profile == 'appstore':
        for key, value in entitlements.items():
            if value and (key.startswith('com.apple.security.temporary-exception.') or key in {
                    'com.apple.security.cs.disable-library-validation',
                    'com.apple.security.cs.allow-unsigned-executable-memory',
                    'com.apple.security.cs.allow-jit',
                    'com.apple.security.cs.allow-dyld-environment-variables',
                    'com.apple.security.cs.disable-executable-page-protection',
                    'com.apple.security.automation.apple-events'}):
                raise ValueError(f'Unexpected Store signing capability: {key}')
    if profile == 'github' and sandbox is not False:
        raise ValueError('GitHub app must use direct-distribution entitlements')


def version_tuple(value):
    return tuple(map(int, (value.split('.') + ['0', '0'])[:3]))


def check_build_versions(path, output):
    # vtool lists each slice separately. Older libraries can use
    # LC_VERSION_MIN_MACOSX instead of LC_BUILD_VERSION.
    slices = re.split(r'^.*\(architecture ([^)]+)\):\s*$', output, flags=re.M)
    entries = zip(slices[1::2], slices[2::2]) if len(slices) > 1 else [('native', output)]
    for arch, item in entries:
        if re.search(r'^\s*cmd LC_VERSION_MIN_MACOSX\s*$', item, re.M):
            field = 'version'
        elif re.search(r'^\s*platform MACOS\s*$', item, re.M):
            field = 'minos'
        else:
            raise ValueError(f'{path} ({arch}): missing macOS build information')
        version = re.search(rf'^\s*{field}\s+(\d+(?:\.\d+){{0,2}})\s*$', item, re.M)
        if not version:
            raise ValueError(f'{path} ({arch}): missing macOS minimum')
        if version_tuple(version[1]) > version_tuple(MINIMUM_MACOS):
            raise ValueError(f'{path} ({arch}) requires macOS {version[1]}, above {MINIMUM_MACOS}')


def check_archive(archive):
    # The final executable only records the linker's target. Inspect the
    # inputs before linking so a newer Rust runtime cannot hide behind it.
    output = subprocess.check_output(['otool', '-arch', 'all', '-l', str(archive)], text=True)
    versions = re.findall(
        r'^\s*cmd LC_VERSION_MIN_MACOSX\s+cmdsize \d+\s+version (\S+)|^\s*minos (\S+)',
        output, re.M)
    if not versions:
        raise ValueError(f'{archive}: missing deployment targets in static archive')
    newest = max((old or new for old, new in versions), key=version_tuple)
    if version_tuple(newest) > version_tuple(MINIMUM_MACOS):
        raise ValueError(f'{archive} contains objects requiring macOS {newest}, above {MINIMUM_MACOS}')


def check_runtime_paths(binaries):
    # Check all slices together, including extensions that inherit the app's
    # CocoaPods settings. A developer toolchain is never a runtime dependency.
    output = subprocess.check_output(
        ['otool', '-arch', 'all', '-l', *map(str, binaries)], text=True)
    for path in re.findall(r'^\s*path (.+) \(offset \d+\)$', output, re.M):
        if '.xctoolchain/' in path or path.startswith(('/Users/', '/Volumes/', '/Applications/')):
            raise ValueError(f'Build-machine path in LC_RPATH: {path}')


def check_plugin_privacy(frameworks):
    plugin = frameworks / 'cryptography_flutter.framework'
    if plugin.is_dir():
        manifest = plugin / 'Resources/PrivacyInfo.xcprivacy'
        try:
            data = plistlib.loads(manifest.read_bytes())
        except (OSError, plistlib.InvalidFileException) as error:
            raise ValueError(f'Missing or invalid plugin privacy manifest: {manifest}') from error
        if not isinstance(data, dict):
            raise ValueError(f'Missing or invalid plugin privacy manifest: {manifest}')


def check_minimum_macos(app):
    contents = app / 'Contents'
    info = plistlib.loads((contents / 'Info.plist').read_bytes())
    if info.get('LSMinimumSystemVersion') != MINIMUM_MACOS:
        raise ValueError(f'LSMinimumSystemVersion must be {MINIMUM_MACOS}')
    main = contents / 'MacOS' / info['CFBundleExecutable']
    binaries = []
    # Include helpers in Resources and extension executables as well as frameworks.
    magics = {bytes.fromhex(value) for value in ('feedface', 'feedfacf', 'cafebabe', 'cafebabf')}
    magics.update({magic[::-1] for magic in magics})
    for path in contents.rglob('*'):
        if path.is_symlink() or not path.is_file():
            continue
        with path.open('rb') as binary:
            if binary.read(4) not in magics:
                continue
        output = subprocess.check_output(['vtool', '-show-build', str(path)], text=True)
        check_build_versions(path.relative_to(app), output)
        binaries.append(path)
    if main not in binaries:
        raise ValueError('Missing Mach-O application executable')
    check_runtime_paths(binaries)


def verify_signed_entitlements(profile, bundle):
    # Report the exact rejected bundle, not just the capability. No private
    # provisioning values or full entitlement payloads need to be logged.
    data = subprocess.check_output(
        ['codesign', '-d', '--entitlements', '-', '--xml', str(bundle)],
        stderr=subprocess.DEVNULL)
    try:
        check_entitlements(profile, plistlib.loads(data))
    except (ValueError, plistlib.InvalidFileException) as error:
        raise ValueError(f'{bundle}: {error}') from error
    print(f'Verified {profile} signing capabilities: {bundle.name}')


def verify(profile, app):
    import check_distribution_components as components
    metadata = json.loads((app / 'Contents/Resources' / METADATA).read_text())
    if metadata.get('profile') != profile or type(metadata.get('fuse')) is not bool:
        raise ValueError('Missing or mismatched signed distribution metadata')
    enabled = metadata['fuse']
    validate(profile, {'CRISP_DISTRIBUTION': profile, 'CRISP_ENABLE_FUSE': str(enabled).lower()})
    components.check_artifact(app, fuse_opt_in=enabled, apple_store=profile == 'appstore')
    frameworks = app / 'Contents/Frameworks'
    check_plugin_privacy(frameworks)
    if profile == 'github' and (frameworks / 'FlutterMacOS.framework').is_dir():
        # A stale Store native-assets cache would otherwise leave a signed
        # direct app that can launch but fails on the first PTY operation.
        if not (frameworks / 'flutter_pty2.framework/flutter_pty2').is_file():
            raise ValueError('Direct macOS app is missing the native PTY framework')
    helper = app / 'Contents/Resources/crispcloud_fuse_bridge'
    if helper.exists() != enabled:
        raise ValueError('FUSE helper disagrees with distribution metadata')
    subprocess.run(['codesign', '--verify', '--deep', '--all-architectures', '--strict', str(app)], check=True)
    verify_signed_entitlements(profile, app)
    # Direct hosts must still keep their app extensions sandboxed.
    for extension in sorted((app / 'Contents/PlugIns').glob('*.appex')):
        verify_signed_entitlements('appstore', extension)
    if enabled:
        subprocess.run(['codesign', '--verify', '--all-architectures', '--strict', str(helper)], check=True)
        data = subprocess.check_output(['codesign', '-d', '--entitlements', '-', '--xml', str(helper)], stderr=subprocess.DEVNULL)
        entitlements = plistlib.loads(data)
        if entitlements.get('com.apple.security.app-sandbox') or entitlements.get('com.apple.security.inherit'):
            raise ValueError('Direct FUSE helper must not inherit a sandbox')
    check_minimum_macos(app)
    print(f'Verified signed {profile} macOS app (FUSE: {enabled})')


def build(profile, fuse, flutter, arguments):
    if any(arg in ('--debug', '--profile') or arg.startswith('--flavor') for arg in arguments):
        raise ValueError('Distribution profiles require the release Runner configuration')
    validate(profile, {'CRISP_DISTRIBUTION': profile, 'CRISP_ENABLE_FUSE': str(fuse).lower()})
    # Do not let subsequent default builds inherit the direct profile.
    config = ROOT / 'macos/Flutter/ephemeral/Distribution.xcconfig'
    config.parent.mkdir(parents=True, exist_ok=True)
    previous = config.read_bytes() if config.exists() else None
    config.write_text(f'CRISP_BUILD_PROFILE = {profile}\nCRISP_APP_ENTITLEMENTS = {ENTITLEMENTS[profile]}\n')
    try:
        # Flutter's generated version settings apply to Runner alone. Pass the
        # same values globally so the Finder extension cannot retain an old
        # CFBundleVersion or resolve it to an empty string during archive/signing.
        pubspec = ROOT / 'pubspec.yaml'
        match = re.search(r'^version:\s*(\S+)\s*$', pubspec.read_text(), re.M) if pubspec.exists() else None
        version = match[1].split('+', 1) if match else []
        values = {'build-name': version[0], 'build-number': version[1] if len(version) > 1 else '1'} if version else {}
        for index, argument in enumerate(arguments):
            for key in ('build-name', 'build-number'):
                if argument.startswith(f'--{key}='):
                    values[key] = argument.split('=', 1)[1]
                elif argument == f'--{key}' and index + 1 < len(arguments):
                    values[key] = arguments[index + 1]
        with tempfile.TemporaryDirectory(prefix='crispcloud-version-') as temporary:
            environment = os.environ.copy()
            if values:
                if not re.fullmatch(r'\d+\.\d+\.\d+', values.get('build-name', '')) or not re.fullmatch(r'\d+', values.get('build-number', '')):
                    raise ValueError('macOS release requires a numeric version and build number')
                parent = environment.get('XCODE_XCCONFIG_FILE')
                text = ''
                if parent:
                    parent_path = str(Path(parent).resolve())
                    if any(c in parent_path for c in ('"', '\n', '\r')):
                        raise ValueError('Unsafe inherited Xcode configuration path')
                    text = f'#include "{parent_path}"\n'
                text += f"FLUTTER_BUILD_NAME = {values['build-name']}\nFLUTTER_BUILD_NUMBER = {values['build-number']}\n"
                settings = Path(temporary) / 'Version.xcconfig'
                settings.write_text(text)
                environment['XCODE_XCCONFIG_FILE'] = str(settings)
            return subprocess.run([flutter, 'build', 'macos', '--release',
                f'--dart-define=CRISP_DISTRIBUTION={profile}',
                f'--dart-define=CRISP_ENABLE_FUSE={str(fuse).lower()}', *arguments], cwd=ROOT, env=environment).returncode
    finally:
        if previous is None:
            config.unlink(missing_ok=True)
        else:
            config.write_bytes(previous)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    builder = commands.add_parser('build')
    builder.add_argument('--profile', choices=ENTITLEMENTS, required=True)
    builder.add_argument('--fuse', action='store_true')
    builder.add_argument('--flutter', default='flutter')
    builder.add_argument('arguments', nargs=argparse.REMAINDER)
    checker = commands.add_parser('verify')
    checker.add_argument('--profile', choices=ENTITLEMENTS, required=True)
    checker.add_argument('--app', type=Path, required=True)
    reader = commands.add_parser('profile')
    reader.add_argument('--app', type=Path, required=True)
    commands.add_parser('stage')
    commands.add_parser('check-archive').add_argument('archive', type=Path)
    args = parser.parse_args()
    try:
        if args.command == 'build':
            arguments = args.arguments[1:] if args.arguments[:1] == ['--'] else args.arguments
            return build(args.profile, args.fuse, args.flutter, arguments)
        if args.command == 'check-archive':
            check_archive(args.archive)
        elif args.command == 'stage':
            output = Path(os.environ['TARGET_BUILD_DIR']) / os.environ['UNLOCALIZED_RESOURCES_FOLDER_PATH']
            print(str(stage(os.environ.get('CRISP_BUILD_PROFILE', 'appstore'), output,
                            os.environ.get('DART_DEFINES', ''))).lower())
        elif args.command == 'profile':
            print(app_profile(args.app))
        else:
            verify(args.profile, args.app)
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f'macOS distribution check failed: {error}\n')
    return 0


if __name__ == '__main__':
    sys.exit(main())

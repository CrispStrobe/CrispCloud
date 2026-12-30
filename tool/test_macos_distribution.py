import base64
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

spec = importlib.util.spec_from_file_location('distribution', Path(__file__).with_name('macos_distribution.py'))
distribution = importlib.util.module_from_spec(spec)
spec.loader.exec_module(distribution)


def encoded(*values):
    return ','.join(base64.b64encode(v.encode()).decode() for v in values)


class ProfileTests(unittest.TestCase):
    def test_runpaths_exclude_machine_specific_toolchains_and_source_paths(self):
        binaries = [Path('Runner'), Path('PlugIns/Share')]
        portable = ' path /usr/lib/swift (offset 12)\n path @loader_path/Frameworks (offset 12)\n'
        with mock.patch.object(subprocess, 'check_output', return_value=portable) as inspect:
            distribution.check_runtime_paths(binaries)
            inspect.assert_called_once_with(
                ['otool', '-arch', 'all', '-l', 'Runner', 'PlugIns/Share'], text=True)
            for path in ('/var/run/cryptex/Metal.xctoolchain/usr/lib/swift/macosx',
                         '/Users/build/Library/DerivedData', '/Volumes/Build Drive/Swift'):
                inspect.return_value = portable + f'Share (architecture arm64):\n path {path} (offset 12)\n'
                with self.assertRaisesRegex(ValueError, 'LC_RPATH'):
                    distribution.check_runtime_paths(binaries)

    def test_plugin_privacy_manifest_must_be_a_packaged_plist(self):
        with tempfile.TemporaryDirectory() as d:
            frameworks = Path(d)
            manifest = frameworks / 'cryptography_flutter.framework/Resources/PrivacyInfo.xcprivacy'
            distribution.check_plugin_privacy(frameworks)
            manifest.parent.mkdir(parents=True)
            for content in (None, b'broken', plistlib.dumps([])):
                if content is not None:
                    manifest.write_bytes(content)
                with self.assertRaisesRegex(ValueError, 'privacy manifest'):
                    distribution.check_plugin_privacy(frameworks)
            manifest.write_bytes(plistlib.dumps({'NSPrivacyTracking': False}))
            distribution.check_plugin_privacy(frameworks)

    def test_archive_rejects_newer_objects_even_when_first_member_is_compatible(self):
        archive = Path('static library.a')
        older = ' cmd LC_VERSION_MIN_MACOSX\n cmdsize 16\n version 10.15\n sdk 26.0\n'
        with mock.patch.object(subprocess, 'check_output') as inspect:
            inspect.return_value = older + ' minos 13.0\n'
            distribution.check_archive(archive)
            inspect.assert_called_once_with(['otool', '-arch', 'all', '-l', str(archive)], text=True)
            inspect.return_value += ' minos 26.0\n minos 11.0\n'
            with self.assertRaisesRegex(ValueError, 'requiring macOS 26.0'):
                distribution.check_archive(archive)
            inspect.return_value = 'Archive without deployment information'
            with self.assertRaisesRegex(ValueError, 'missing deployment targets'):
                distribution.check_archive(archive)

    @unittest.skipUnless(sys.platform == 'darwin', 'requires Xcode tools')
    def test_native_static_archive_inspection(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            archive = root / 'fixture.a'
            for version in ('13.0', '14.0'):
                obj = root / f'{version}.o'
                subprocess.run(['clang', '-x', 'c', '-c', '-',
                                f'-mmacosx-version-min={version}', '-o', str(obj)],
                               input=b'int example(void) { return 0; }\n', check=True)
                subprocess.run(['ar', 'rcs', str(archive), str(obj)], check=True)
                if version == '13.0':
                    distribution.check_archive(archive)
                else:
                    with self.assertRaisesRegex(ValueError, 'requiring macOS 14.0'):
                        distribution.check_archive(archive)

    @unittest.skipIf(os.name == 'nt', 'Xcode shell phase')
    def test_direct_to_store_switch_clears_only_the_embedded_pty(self):
        root = distribution.ROOT / 'macos'
        with tempfile.TemporaryDirectory() as d:
            contents = Path(d) / 'CrispCloud.app/Contents'
            pty = contents / 'Frameworks/flutter_pty2.framework'
            other = contents / 'Frameworks/App.framework'
            source = Path(d) / 'native_assets/flutter_pty2.framework'
            for framework in (pty, other, source):
                framework.mkdir(parents=True)
            for profile, config in [('github', 'Release'), ('appstore', 'Debug'), ('appstore', 'Release')]:
                env = dict(os.environ, SRCROOT=str(root), TARGET_BUILD_DIR=d,
                           UNLOCALIZED_RESOURCES_FOLDER_PATH='CrispCloud.app/Contents/Resources',
                           CONFIGURATION=config, CRISP_BUILD_PROFILE=profile,
                           DART_DEFINES=encoded('CRISP_DISTRIBUTION=' + profile))
                subprocess.run(['sh', str(root / 'build_fuse_bridge.sh')], env=env, check=True)
                self.assertEqual(pty.exists(), profile == 'github' or config == 'Debug')
                self.assertTrue(other.is_dir())
                self.assertTrue(source.is_dir())

    def test_project_and_pods_match_supported_minimum(self):
        root = distribution.ROOT / 'macos'
        values = [line.split('=')[1].strip(' ;') for line in
                  (root / 'Runner.xcodeproj/project.pbxproj').read_text().splitlines()
                  if 'MACOSX_DEPLOYMENT_TARGET =' in line]
        self.assertEqual(set(values), {distribution.MINIMUM_MACOS})
        self.assertIn(f"platform :osx, '{distribution.MINIMUM_MACOS}'", (root / 'Podfile').read_text())

    def test_every_architecture_must_support_the_declared_version(self):
        binary = 'Resources/helper'
        intel = 'helper (architecture x86_64):\n cmd LC_VERSION_MIN_MACOSX\n version 11.0\n sdk 26.0\n'
        arm = 'helper (architecture arm64):\n cmd LC_BUILD_VERSION\n platform MACOS\n minos '
        distribution.check_build_versions(binary, intel + arm + '13.0.0')
        for value in ('13.0.1', '13.1', '14.0'):
            with self.assertRaisesRegex(ValueError, 'helper .*arm64.*requires'):
                distribution.check_build_versions(binary, intel + arm + value)
        for invalid in ('', 'platform IOS\n minos 13.0', 'platform MACOS\n minos invalid'):
            with self.assertRaisesRegex(ValueError, 'missing macOS'):
                distribution.check_build_versions(binary, invalid)

    def test_rejects_stale_app_minimum_and_newer_nested_helper(self):
        with tempfile.TemporaryDirectory() as d:
            app = Path(d)
            contents = app / 'Contents'
            main = contents / 'MacOS/CrispCloud'
            helper = contents / 'PlugIns/Test.appex/Contents/MacOS/helper'
            for path in (main, helper):
                path.parent.mkdir(parents=True)
                path.write_bytes(bytes.fromhex('cffaedfe'))
            for version in ('12.0', '14.0', '13.0'):
                (contents / 'Info.plist').write_bytes(plistlib.dumps({
                    'CFBundleExecutable': main.name, 'LSMinimumSystemVersion': version}))
                if version != '13.0':
                    with self.assertRaisesRegex(ValueError, 'LSMinimumSystemVersion'):
                        distribution.check_minimum_macos(app)
            def vtool(args, **kwargs):
                return ' platform MACOS\n minos ' + ('14.0' if args[-1] == str(helper) else '13.0')
            with mock.patch.object(subprocess, 'check_output', side_effect=vtool):
                with self.assertRaisesRegex(ValueError, 'helper .*requires macOS 14'):
                    distribution.check_minimum_macos(app)

    def test_store_refuses_optional_copyleft_helper(self):
        with self.assertRaisesRegex(ValueError, 'exclude FUSE'):
            distribution.validate('appstore', {'CRISP_ENABLE_FUSE': 'true'})

    def test_native_dart_profile_mismatch_is_rejected(self):
        with self.assertRaisesRegex(ValueError, 'disagree'):
            distribution.validate('github', {})

    def test_duplicate_defines_use_actual_last_value(self):
        values = distribution.defines(encoded('CRISP_ENABLE_FUSE=true', 'CRISP_ENABLE_FUSE=false'))
        self.assertFalse(distribution.validate('appstore', values))

    def test_build_failure_restores_default_configuration(self):
        with tempfile.TemporaryDirectory() as d, mock.patch.object(distribution, 'ROOT', Path(d)):
            with mock.patch.object(subprocess, 'run', side_effect=OSError('missing compiler')):
                with self.assertRaises(OSError):
                    distribution.build('github', True, 'flutter', [])
            self.assertFalse((Path(d) / 'macos/Flutter/ephemeral/Distribution.xcconfig').exists())

    def test_release_wrapper_refuses_debug_build_mode(self):
        with self.assertRaisesRegex(ValueError, 'release Runner'):
            distribution.build('appstore', False, 'flutter', ['--debug'])

    def test_targeted_override_does_not_unsandbox_extension(self):
        with tempfile.TemporaryDirectory() as d, mock.patch.object(distribution, 'ROOT', Path(d)):
            def compiler(command, **kwargs):
                config = Path(d) / 'macos/Flutter/ephemeral/Distribution.xcconfig'
                text = config.read_text()
                self.assertIn('CRISP_APP_ENTITLEMENTS = Runner/Direct.entitlements', text)
                self.assertNotIn('\nCODE_SIGN_ENTITLEMENTS', text)
                self.assertIn('--dart-define=CRISP_DISTRIBUTION=github', command)
                return subprocess.CompletedProcess(command, 0)
            with mock.patch.object(subprocess, 'run', side_effect=compiler):
                self.assertEqual(distribution.build('github', False, 'flutter', ['--no-pub']), 0)

    def test_runner_and_extension_share_version_and_inherited_settings(self):
        with tempfile.TemporaryDirectory() as d, mock.patch.object(distribution, 'ROOT', Path(d)):
            (Path(d) / 'pubspec.yaml').write_text('version: 1.3.4+32\n')
            parent = Path(d) / 'Existing.xcconfig'
            parent.write_text('ARCHS = arm64\n')
            settings_path = None
            def compiler(command, **kwargs):
                nonlocal settings_path
                settings_path = Path(kwargs['env']['XCODE_XCCONFIG_FILE'])
                text = settings_path.read_text()
                self.assertIn(f'#include "{parent.resolve()}"', text)
                self.assertIn('FLUTTER_BUILD_NAME = 1.3.5\n', text)
                self.assertIn('FLUTTER_BUILD_NUMBER = 44\n', text)
                return subprocess.CompletedProcess(command, 0)
            with mock.patch.dict(distribution.os.environ, {'XCODE_XCCONFIG_FILE': str(parent)}), mock.patch.object(subprocess, 'run', side_effect=compiler):
                self.assertEqual(distribution.build('appstore', False, 'flutter', ['--build-name=1.3.5', '--build-number', '44']), 0)
            self.assertFalse(settings_path.exists())
            self.assertEqual(parent.read_text(), 'ARCHS = arm64\n')

    def test_release_targets_disable_xcode_debug_entitlement_injection(self):
        project = (distribution.ROOT / 'macos/Runner.xcodeproj/project.pbxproj').read_text()
        # The four signed targets have separate Release, Debug and Profile
        # configurations. Ensure only Release disables injection.
        import re
        configs = re.findall(
            r'/\* (Release|Debug|Profile) \*/ = \{\n\s+isa = XCBuildConfiguration;'
            r'(.*?)\n\s+name = \1;', project, flags=re.S)
        found = set()
        for name, config in configs:
            setting = re.search(r'CODE_SIGN_ENTITLEMENTS = (.*?);', config)
            if not setting:
                continue
            if name == 'Release':
                self.assertIn('CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO;', config)
                found.add(setting.group(1).strip('"'))
            else:
                self.assertNotIn('CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO;', config)
        self.assertEqual(found, {'$(CRISP_APP_ENTITLEMENTS)',
            'FinderExtension/FinderExtension.entitlements',
            'ShareExtension/ShareExtension.entitlements',
            'CrispCloudFileProvider/CrispCloudFileProvider.entitlements'})

    def test_both_release_profiles_reject_debugging_entitlements_with_bundle_path(self):
        for profile in ('appstore', 'github'):
            for key in ('get-task-allow', 'com.apple.security.get-task-allow'):
                bundle = Path('CrispCloud.app/Contents/PlugIns/FinderExtension.appex')
                vals = {'com.apple.security.app-sandbox': profile == 'appstore', key: True}
                with mock.patch.object(subprocess, 'check_output', return_value=plistlib.dumps(vals)):
                    with self.assertRaisesRegex(ValueError, 'FinderExtension.appex: .*get-task-allow'):
                        distribution.verify_signed_entitlements(profile, bundle)
                vals[key] = False
                distribution.check_entitlements(profile, vals)

    def test_entitlement_policy_rejects_swapped_signed_profiles(self):
        for profile, sandbox in [('github', True), ('appstore', False)]:
            with self.subTest(profile=profile), self.assertRaises(ValueError):
                distribution.check_entitlements(profile, {'com.apple.security.app-sandbox': sandbox})

    def test_store_rejects_debug_and_direct_loader_capabilities(self):
        for key in ['com.apple.security.cs.disable-library-validation',
                    'com.apple.security.cs.allow-unsigned-executable-memory',
                    'com.apple.security.cs.allow-jit', 'com.apple.security.automation.apple-events',
                    'com.apple.security.temporary-exception.files.absolute-path.read-write',
                    'get-task-allow']:
            with self.subTest(key=key), self.assertRaises(ValueError):
                distribution.check_entitlements('appstore', {'com.apple.security.app-sandbox': True, key: True})

    def test_committed_store_and_direct_entitlements(self):
        root = distribution.ROOT / 'macos'
        for profile, name in distribution.ENTITLEMENTS.items():
            distribution.check_entitlements(profile, plistlib.loads((root / name).read_bytes()))

    def test_direct_flutter_bundle_must_have_a_pty_and_sandboxed_extensions(self):
        with tempfile.TemporaryDirectory() as d:
            app = Path(d) / 'CrispCloud.app'
            distribution.stage('github', app / 'Contents/Resources', encoded('CRISP_DISTRIBUTION=github'))
            frameworks = app / 'Contents/Frameworks'
            (frameworks / 'FlutterMacOS.framework').mkdir(parents=True)
            with self.assertRaisesRegex(ValueError, 'missing the native PTY'):
                distribution.verify('github', app)
            (frameworks / 'flutter_pty2.framework').mkdir()
            (frameworks / 'flutter_pty2.framework/flutter_pty2').write_bytes(b'fixture')
            (app / 'Contents/PlugIns/FinderExtension.appex').mkdir(parents=True)
            with mock.patch.object(subprocess, 'run'), mock.patch.object(
                    subprocess, 'check_output', return_value=plistlib.dumps({})):
                with self.assertRaisesRegex(ValueError, 'must be sandboxed'):
                    distribution.verify('github', app)

    @unittest.skipUnless(sys.platform == 'darwin', 'native macOS signing acceptance')
    def test_real_signed_native_apps_obey_profile_boundary(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            source = root / 'main.c'
            source.write_text('int main(void) { return 0; }\n')
            for profile, entitlements in distribution.ENTITLEMENTS.items():
                app = root / f'{profile}.app'
                macos = app / 'Contents/MacOS'
                macos.mkdir(parents=True)
                subprocess.run(['clang', '-mmacosx-version-min=13.0', str(source), '-o', str(macos / 'fixture')], check=True)
                (app / 'Contents/Info.plist').write_bytes(plistlib.dumps({
                    'CFBundleExecutable': 'fixture', 'CFBundleIdentifier': 'test.crisp.' + profile,
                    'CFBundlePackageType': 'APPL', 'LSMinimumSystemVersion': '13.0'}))
                distribution.stage(profile, app / 'Contents/Resources', encoded('CRISP_DISTRIBUTION=' + profile))
                subprocess.run(['codesign', '--force', '--sign', '-', '--entitlements',
                    str(distribution.ROOT / 'macos' / entitlements), str(app)], check=True)
                distribution.verify(profile, app)
                other = 'github' if profile == 'appstore' else 'appstore'
                with self.assertRaisesRegex(ValueError, 'metadata'):
                    distribution.verify(other, app)
                # Correctly signed metadata cannot disguise the host's actual sandbox.
                distribution.stage(other, app / 'Contents/Resources', encoded('CRISP_DISTRIBUTION=' + other))
                subprocess.run(['codesign', '--force', '--sign', '-', '--entitlements',
                    str(distribution.ROOT / 'macos' / entitlements), str(app)], check=True)
                with self.assertRaisesRegex(ValueError, 'sandboxed|direct-distribution'):
                    distribution.verify(other, app)


if __name__ == '__main__':
    unittest.main()

import importlib.util
import os
from pathlib import Path
import plistlib
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest import mock


SPEC = importlib.util.spec_from_file_location('check_archive', Path(__file__).resolve().parents[1] / 'check_archive.py')
archive_check = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(archive_check)


class ArchiveTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.app = self.root / 'Products/Applications/Mural.app'
        self.app.mkdir(parents=True)
        for filename in ('Mural', 'Assets.car'):
            (self.app / filename).touch()
        (self.app / 'PrivacyInfo.xcprivacy').write_bytes(plistlib.dumps({
            'NSPrivacyTracking': False,
            'NSPrivacyTrackingDomains': [],
            'NSPrivacyAccessedAPITypes': [{
                'NSPrivacyAccessedAPIType': 'NSPrivacyAccessedAPICategoryUserDefaults',
                'NSPrivacyAccessedAPITypeReasons': ['CA92.1'],
            }],
            'NSPrivacyCollectedDataTypes': self.collected_data_types(),
        }))
        self.info = {
            'MinimumOSVersion': '17.0',
            'CFBundleSupportedPlatforms': ['iPhoneOS'],
            'UIDeviceFamily': [1],
            'CFBundleExecutable': 'Mural',
            'CFBundlePackageType': 'APPL',
            'CFBundleIdentifier': 'org.publisher.mural',
            'CFBundleVersion': '2',
            'CFBundleShortVersionString': '1.2.0',
            'CFBundleIcons': {'CFBundlePrimaryIcon': {'CFBundleIconName': 'AppIcon'}},
            'NSMicrophoneUsageDescription': 'Microphone use description',
            'NSSpeechRecognitionUsageDescription': 'Speech recognition description',
            'NSLocalNetworkUsageDescription': 'Local network description',
            'NSAppTransportSecurity': {'NSAllowsLocalNetworking': True},
        }
        self.product = {key: self.info[key] for key in ('CFBundleIdentifier', 'CFBundleShortVersionString', 'CFBundleVersion')}
        self.product['ApplicationPath'] = 'Applications/Mural.app'
        self.archive_plist = self.root / 'Info.plist'
        self.archive_plist.write_bytes(plistlib.dumps({'ApplicationProperties': self.product}))

    @staticmethod
    def collected_data_types():
        return [{
            'NSPrivacyCollectedDataType': data_type,
            'NSPrivacyCollectedDataTypeLinked': True,
            'NSPrivacyCollectedDataTypeTracking': False,
            'NSPrivacyCollectedDataTypePurposes': ['NSPrivacyCollectedDataTypePurposeAppFunctionality'],
        } for data_type in ('NSPrivacyCollectedDataTypeOtherUserContent',)]

    def check(self, submission=False):
        (self.app / 'Info.plist').write_bytes(plistlib.dumps(self.info, fmt=plistlib.FMT_BINARY))
        return archive_check.metadata_errors(self.root, submission)

    def test_ci_archive_can_be_checked_before_operator_urls_are_set(self):
        self.assertEqual(self.check(), [])
        self.assertEqual(len(self.check(submission=True)), 2)

    def test_organizer_and_bundled_app_must_identify_the_same_build(self):
        self.info.update(MuralPrivacyURL='https://publisher.org/privacy', MuralSupportURL='https://publisher.org/support')
        for key, wrong in [('ApplicationPath', 'Applications/Other.app'), ('CFBundleIdentifier', 'org.publisher.other'),
                           ('CFBundleShortVersionString', '1.1.0'), ('CFBundleVersion', '1'), ('CFBundleVersion', 2)]:
            for value in (None, wrong):
                properties = self.product.copy()
                if value is None:
                    del properties[key]
                else:
                    properties[key] = value
                self.archive_plist.write_bytes(plistlib.dumps({'ApplicationProperties': properties}, fmt=plistlib.FMT_BINARY))
                for submission in (False, True):
                    with self.subTest(key=key, value=value, submission=submission):
                        errors = self.check(submission=submission)
                        self.assertEqual(len(errors), 1, errors)
                        self.assertIn(key, errors[0])

    def test_missing_generic_and_unreadable_archives_stop_before_binary_inspection(self):
        self.check()
        self.archive_plist.unlink()
        for payload in [None, b'bad', b'<?xml version="1.0"?><plist><dict>', plistlib.dumps([]),
                        plistlib.dumps({'ArchiveVersion': 2}), plistlib.dumps({'ApplicationProperties': []})]:
            if payload is not None:
                self.archive_plist.write_bytes(payload)
            with self.subTest(payload=payload), mock.patch.object(subprocess, 'run') as run, mock.patch.object(sys, 'argv', ['check_archive.py', str(self.root)]):
                with self.assertRaisesRegex(SystemExit, 'archive Info.plist'):
                    archive_check.main()
                run.assert_not_called()

    def test_only_submission_requires_signer_and_stops_on_identity_failure(self):
        self.info.update(MuralPrivacyURL='https://publisher.org/privacy', MuralSupportURL='https://publisher.org/support')
        self.assertEqual(self.check(), [])
        args = ['check_archive.py', str(self.root)]
        with mock.patch.object(subprocess, 'run') as run, mock.patch.object(sys, 'argv', args), mock.patch('builtins.print'), mock.patch.object(archive_check, 'verify_archive_symbols') as symbols:
            run.side_effect = lambda command, **kwargs: mock.Mock(stdout=(ArchiveBinaryTests.header if command[1] == 'otool' else ArchiveBinaryTests.report))
            archive_check.main()
            self.assertEqual(run.call_count, 2)
            self.assertEqual(run.call_args_list[0].args[0][0:5], ['xcrun', 'otool', '-arch', 'all', '-hv'])
            self.assertEqual(run.call_args.args[0][:2], ['xcrun', 'dyld_info'])
            symbols.assert_called_once_with(self.root, self.app / 'Mural', ['arm64'])
            args.extend(['--submission', '--expected-version', '1.2.0', '--first-upload', '--expected-team-id', 'A123456789', '--expected-bundle-id', 'org.publisher.other'])
            with self.assertRaisesRegex(SystemExit, 'CFBundleIdentifier'):
                archive_check.main()

    def test_each_device_slice_must_independently_support_ios17_before_signing(self):
        self.info.update(MuralPrivacyURL='https://publisher.org/privacy', MuralSupportURL='https://publisher.org/support')
        self.assertEqual(self.check(), [])
        reports = [ArchiveBinaryTests.header + ArchiveBinaryTests.header.replace(' ALL ', ' E '), ArchiveBinaryTests.report,
                   ArchiveBinaryTests.report.replace('[arm64]', '[arm64e]').replace('weak-link', '         ')]
        args = ['check_archive.py', str(self.root), '--submission', '--expected-version', '1.2.0', '--first-upload', '--expected-team-id', 'A123456789', '--expected-bundle-id', self.info['CFBundleIdentifier']]
        with mock.patch.object(subprocess, 'run', side_effect=[mock.Mock(stdout=text) for text in reports]) as run, mock.patch.object(sys, 'argv', args):
            with self.assertRaisesRegex(SystemExit, 'arm64e: .*weak-linked'):
                archive_check.main()
            self.assertEqual([call.args[0][3] for call in run.call_args_list], ['all', 'arm64', 'arm64e'])

    def test_submission_checks_the_actual_archived_build_against_the_operator_baseline(self):
        self.info.update(MuralPrivacyURL='https://publisher.org/privacy', MuralSupportURL='https://publisher.org/support')
        for candidate, previous, accepted in [('10', '9.99', True), ('2.10', '2.9.99', True), ('2.1.1', '2.1', True),
                                               ('2', '2.0.0', False), ('2.01', '2.1.0', False), ('9.99', '10', False),
                                               ('２', '1', False), ('2', 'unconfirmed', False), ('2', '１', False)]:
            with self.subTest(candidate=candidate, previous=previous):
                self.info['CFBundleVersion'] = candidate
                self.product['CFBundleVersion'] = candidate
                self.archive_plist.write_bytes(plistlib.dumps({'ApplicationProperties': self.product}))
                self.check()
                errors = archive_check.metadata_errors(self.root, submission=True, last_uploaded_build=previous)
                if accepted:
                    self.assertEqual(errors, [])
                else:
                    self.assertTrue(any('build' in error.lower() or 'CFBundleVersion' in error for error in errors), errors)

    def test_submission_requires_exactly_one_build_history_choice_before_invoking_xcode(self):
        identity = ['--submission', '--expected-team-id', 'A123456789', '--expected-bundle-id', self.info['CFBundleIdentifier']]
        listing = identity + ['--expected-version', '1.2.0']
        for options in [listing, listing + ['--first-upload', '--last-uploaded-build', '1'], ['--last-uploaded-build', '1'], ['--first-upload'],
                        identity + ['--first-upload'], ['--expected-version', '1.2.0']]:
            with self.subTest(options=options), mock.patch.object(sys, 'argv', ['check_archive.py', str(self.root), *options]), mock.patch('sys.stderr'), mock.patch.object(subprocess, 'run') as run:
                with self.assertRaises(SystemExit) as stopped:
                    archive_check.main()
                self.assertEqual(stopped.exception.code, 2)
                run.assert_not_called()

    def test_submission_cli_rejects_reused_build_before_binary_and_signing_checks(self):
        self.info.update(MuralPrivacyURL='https://publisher.org/privacy', MuralSupportURL='https://publisher.org/support')
        self.check()
        args = ['check_archive.py', str(self.root), '--submission', '--expected-team-id', 'A123456789',
                '--expected-bundle-id', self.info['CFBundleIdentifier'], '--expected-version', '1.2.0', '--last-uploaded-build', '2.0']
        with mock.patch.object(sys, 'argv', args), mock.patch.object(subprocess, 'run') as run:
            with self.assertRaisesRegex(SystemExit, 'increase MURAL_BUILD_NUMBER and archive again'):
                archive_check.main()
            run.assert_not_called()

    def test_build_history_cannot_qualify_an_archive_from_another_marketing_version(self):
        self.info.update(MuralPrivacyURL='https://publisher.org/privacy', MuralSupportURL='https://publisher.org/support')
        self.assertEqual(self.check(submission=True), [])
        args = ['check_archive.py', str(self.root), '--submission', '--expected-team-id', 'A123456789',
                '--expected-bundle-id', self.info['CFBundleIdentifier'], '--expected-version', '1.3.0']
        for history in [['--first-upload'], ['--last-uploaded-build', '1']]:
            with self.subTest(history=history), mock.patch.object(sys, 'argv', args + history), mock.patch.object(subprocess, 'run') as run:
                with self.assertRaisesRegex(SystemExit, r"CFBundleShortVersionString '1\.2\.0'.*App Store version '1\.3\.0'"):
                    archive_check.main()
                run.assert_not_called()

    def test_marketing_version_requires_ascii_digits_even_if_archive_and_listing_agree(self):
        self.info.update(MuralPrivacyURL='https://publisher.org/privacy', MuralSupportURL='https://publisher.org/support', CFBundleShortVersionString='１.２.０')
        self.product['CFBundleShortVersionString'] = self.info['CFBundleShortVersionString']
        self.archive_plist.write_bytes(plistlib.dumps({'ApplicationProperties': self.product}))
        self.assertEqual(self.check(), ['Invalid CFBundleShortVersionString'])
        self.assertEqual(archive_check.metadata_errors(self.root, submission=True, expected_version='１.２.０'), ['Invalid CFBundleShortVersionString'])

    def test_equivalent_minimum_versions_match_in_plist_and_binary(self):
        for minimum in ('17', '17.0', '17.0.0'):
            with self.subTest(minimum=minimum):
                self.info['MinimumOSVersion'] = minimum
                self.assertEqual(self.check(), [])
                report = ArchiveBinaryTests.report.replace('17.0 ', minimum + ' ')
                self.assertEqual(archive_check.binary_errors(report), [])

    def test_missing_or_conflicting_install_metadata_fails_both_archive_modes(self):
        self.info.update(MuralPrivacyURL='https://publisher.org/privacy', MuralSupportURL='https://publisher.org/support')
        invalid_values = {
            'MinimumOSVersion': ('16.0', '18.0', '17.0.1', '17.0beta', 17),
            'CFBundleSupportedPlatforms': (['iPhoneSimulator'], ['iPhoneOS', 'iPhoneSimulator'], 'iPhoneOS'),
            'UIDeviceFamily': ([2], [1, 2], ['1'], [True], [1.0], 1),
            'CFBundleExecutable': ('$(EXECUTABLE_NAME)', 'Other', '../Mural'),
            'CFBundlePackageType': ('FMWK', ''),
        }
        for field, values in invalid_values.items():
            original = self.info.pop(field)
            for value in (None, *values):
                if value is not None:
                    self.info[field] = value
                for submission in (False, True):
                    with self.subTest(field=field, value=value, submission=submission):
                        errors = self.check(submission=submission)
                        self.assertEqual(len(errors), 1, errors)
                        self.assertIn(field, errors[0])
            self.info[field] = original

    def test_submission_reads_expanded_values_and_rejects_placeholders(self):
        self.info.update(MuralPrivacyURL='https://publisher.org/privacy', MuralSupportURL='https://publisher.org/support')
        self.assertEqual(self.check(submission=True), [])
        self.info.update(MuralPrivacyURL='$(MURAL_PRIVACY_URL)', MuralSupportURL='https://example.org/support', CFBundleVersion='')
        errors = self.check(submission=True)
        for field in ('MuralPrivacyURL', 'MuralSupportURL', 'CFBundleVersion'):
            self.assertTrue(any(field in error for error in errors), errors)

    def test_archive_rejects_missing_manifest_or_obsolete_sdk(self):
        (self.app / 'PrivacyInfo.xcprivacy').unlink()
        (self.app / 'Frameworks/WebRTC.framework').mkdir(parents=True)
        self.assertEqual(len(self.check()), 2)

    def test_archive_requires_permission_copy_and_non_tracking_manifest(self):
        self.info['NSSpeechRecognitionUsageDescription'] = ''
        (self.app / 'PrivacyInfo.xcprivacy').write_bytes(plistlib.dumps({
            'NSPrivacyTracking': False,
            'NSPrivacyTrackingDomains': ['tracker.example'],
            'NSPrivacyAccessedAPITypes': [{
                'NSPrivacyAccessedAPIType': 'NSPrivacyAccessedAPICategoryUserDefaults',
                'NSPrivacyAccessedAPITypeReasons': ['CA92.1'],
            }],
            'NSPrivacyCollectedDataTypes': self.collected_data_types(),
        }))
        errors = self.check()
        self.assertTrue(any('NSSpeechRecognitionUsageDescription' in error for error in errors))
        self.assertTrue(any('tracking domains' in error for error in errors))

    def test_bundled_permission_prompts_require_displayable_expanded_strings_in_both_modes(self):
        self.info.update(MuralPrivacyURL='https://publisher.org/privacy', MuralSupportURL='https://publisher.org/support')
        for key in ('NSMicrophoneUsageDescription', 'NSSpeechRecognitionUsageDescription', 'NSLocalNetworkUsageDescription'):
            for value in (None, False, 42, ['a reason'], {'reason': 'text'}, b'text', ' \t\n', '\u200b',
                          'Usage: $(MURAL_PROMPT)', '${PRODUCT_NAME} uses the microphone', 'Text\x00after'):
                if value is None:
                    self.info.pop(key)
                else:
                    self.info[key] = value
                for submission in (False, True):
                    with self.subTest(key=key, value=value, submission=submission):
                        errors = self.check(submission=submission)
                        self.assertEqual(len(errors), 1, errors)
                        self.assertIn(key, errors[0])
            self.info[key] = '点按“说话”时使用麦克风。\n也可以直接输入文字。'
        self.assertEqual(self.check(), [])
        self.assertEqual(self.check(submission=True), [])

    def test_archive_allows_only_local_http_exceptions(self):
        invalid = [
            {},
            {'NSAllowsLocalNetworking': False},
            {'NSAllowsLocalNetworking': 1},
            {'NSAllowsLocalNetworking': 1.0},
            {'NSAllowsLocalNetworking': 'YES'},
            ['NSAllowsLocalNetworking'],
            {'NSAllowsLocalNetworking': True, 'NSAllowsArbitraryLoads': True},
            {'NSAllowsLocalNetworking': True, 'NSExceptionDomains': {'example.org': {}}},
        ]
        for value in invalid:
            with self.subTest(value=value):
                self.info['NSAppTransportSecurity'] = value
                self.assertTrue(any('App Transport Security' in error for error in self.check()))

        self.info['NSAppTransportSecurity'] = {'NSAllowsLocalNetworking': True}
        self.assertEqual(self.check(), [])

    def test_archive_requires_compiled_app_icon_declaration(self):
        self.info['CFBundleIcons'] = {'CFBundlePrimaryIcon': {}}
        self.assertTrue(any('AppIcon' in error for error in self.check()))

    def test_privacy_manifest_requires_user_content_for_configurable_translation(self):
        manifest = {
            'NSPrivacyTracking': False,
            'NSPrivacyTrackingDomains': [],
            'NSPrivacyAccessedAPITypes': [{
                'NSPrivacyAccessedAPIType': 'NSPrivacyAccessedAPICategoryUserDefaults',
                'NSPrivacyAccessedAPITypeReasons': ['CA92.1'],
            }],
            'NSPrivacyCollectedDataTypes': [],
        }
        errors = archive_check.privacy_errors(manifest)
        self.assertTrue(any('OtherUserContent' in error for error in errors))

    def test_privacy_manifest_rejects_incomplete_or_duplicate_collection_declarations(self):
        declaration = self.collected_data_types()[0]
        invalid = dict(declaration, NSPrivacyCollectedDataTypeLinked='yes')
        manifest = {
            'NSPrivacyTracking': False,
            'NSPrivacyTrackingDomains': [],
            'NSPrivacyAccessedAPITypes': [{
                'NSPrivacyAccessedAPIType': 'NSPrivacyAccessedAPICategoryUserDefaults',
                'NSPrivacyAccessedAPITypeReasons': ['CA92.1'],
            }],
            'NSPrivacyCollectedDataTypes': [invalid, dict(declaration)],
        }

        errors = archive_check.privacy_errors(manifest)

        self.assertTrue(any('linked' in error for error in errors))
        self.assertTrue(any('Duplicate' in error for error in errors))

    def test_privacy_manifest_rejects_unknown_data_type_and_purpose(self):
        declaration = dict(self.collected_data_types()[0],
                           NSPrivacyCollectedDataTypePurposes=['NSPrivacyCollectedDataTypePurposeImaginary'])
        unknown = dict(self.collected_data_types()[0], NSPrivacyCollectedDataType='NSPrivacyCollectedDataTypeTypo')
        manifest = {
            'NSPrivacyTracking': False,
            'NSPrivacyTrackingDomains': [],
            'NSPrivacyAccessedAPITypes': [{
                'NSPrivacyAccessedAPIType': 'NSPrivacyAccessedAPICategoryUserDefaults',
                'NSPrivacyAccessedAPITypeReasons': ['CA92.1'],
            }],
            'NSPrivacyCollectedDataTypes': [declaration, unknown],
        }

        errors = archive_check.privacy_errors(manifest)

        self.assertTrue(any('identifier' in error for error in errors))
        self.assertTrue(any('purposes' in error for error in errors))

    def test_privacy_manifest_does_not_classify_apple_speech_audio_as_app_collection(self):
        with (Path(__file__).resolve().parents[2] / 'apps/ios/App/PrivacyInfo.xcprivacy').open('rb') as source:
            privacy = plistlib.load(source)
        data_types = {item['NSPrivacyCollectedDataType'] for item in privacy['NSPrivacyCollectedDataTypes']}
        self.assertNotIn('NSPrivacyCollectedDataTypeAudioData', data_types)
        self.assertIn('NSPrivacyCollectedDataTypeOtherUserContent', data_types)

    def test_bundled_manifest_must_match_mural_disclosures_in_both_archive_modes(self):
        self.info.update(MuralPrivacyURL='https://publisher.org/privacy', MuralSupportURL='https://publisher.org/support')
        path = self.app / 'PrivacyInfo.xcprivacy'
        original = path.read_bytes()
        declaration = self.collected_data_types()[0]
        collection = 'NSPrivacyCollectedDataTypes'
        apis = 'NSPrivacyAccessedAPITypes'
        defaults = plistlib.loads(original)[apis][0]
        functionality = 'NSPrivacyCollectedDataTypePurposeAppFunctionality'
        cases = (
            (collection, [dict(declaration, NSPrivacyCollectedDataTypeTracking=True)], 'tracking'),
            (collection, [dict(declaration, NSPrivacyCollectedDataTypeLinked=False)], 'linked'),
            (collection, [declaration, dict(declaration, NSPrivacyCollectedDataType='NSPrivacyCollectedDataTypeAudioData')], 'identifier'),
            (collection, [dict(declaration, NSPrivacyCollectedDataTypePurposes=[functionality, 'NSPrivacyCollectedDataTypePurposeAnalytics'])], 'purposes'),
            (collection, [dict(declaration, NSPrivacyCollectedDataTypePurposes=[{}])], 'purposes'),
            (collection, [dict(declaration, NSPrivacyCollectedDataType=[])], 'identifier'),
            (apis, [defaults, dict(NSPrivacyAccessedAPIType='NSPrivacyAccessedAPICategoryFileTimestamp', NSPrivacyAccessedAPITypeReasons=['C617.1'])], 'UserDefaults'),
        )
        for key, value, diagnostic in cases:
            manifest = plistlib.loads(original)
            manifest[key] = value
            path.write_bytes(plistlib.dumps(manifest))
            for submission in (False, True):
                with self.subTest(value=value, submission=submission):
                    self.assertTrue(any(diagnostic in error for error in self.check(submission)))

    def test_submission_rejects_placeholder_bundle_identifier_segments(self):
        for bundle_id in ('com.example.mural', 'org.mural.test', 'org.mural.invalid'):
            with self.subTest(bundle_id=bundle_id):
                self.info['CFBundleIdentifier'] = bundle_id
                self.info.update(MuralPrivacyURL='https://publisher.org/privacy', MuralSupportURL='https://publisher.org/support')
                self.assertTrue(any('MURAL_BUNDLE_ID' in error for error in self.check(submission=True)))

    def test_submission_rejects_private_or_malformed_website_hosts(self):
        self.info.update(MuralPrivacyURL='https://publisher.org/privacy', MuralSupportURL='https://publisher.org/support')
        for value in ('https://192.168.1.2/privacy', 'https://[::1]/privacy', 'https://bad..host/privacy', 'https://publisher.local/privacy'):
            with self.subTest(value=value):
                self.info['MuralPrivacyURL'] = value
                self.assertTrue(any('MuralPrivacyURL' in error for error in self.check(submission=True)))

    def test_submission_rejects_invalid_url_ports_without_throwing(self):
        self.info.update(MuralPrivacyURL='https://publisher.org:99999/privacy', MuralSupportURL='https://publisher.org/support')
        self.assertTrue(any('MuralPrivacyURL' in error for error in self.check(submission=True)))

    def test_archive_requires_user_defaults_reason_declaration(self):
        manifest = {
            'NSPrivacyTracking': False,
            'NSPrivacyTrackingDomains': [],
            'NSPrivacyAccessedAPITypes': [],
            'NSPrivacyCollectedDataTypes': self.collected_data_types(),
        }
        self.assertTrue(any('UserDefaults' in error for error in archive_check.privacy_errors(manifest)))

    def test_archive_requires_three_part_marketing_version(self):
        for version in ('1', '1.2', '1.2.0.1', 'v1.2.0'):
            with self.subTest(version=version):
                self.info['CFBundleShortVersionString'] = version
                self.assertTrue(any('CFBundleShortVersionString' in error for error in self.check()))


class ArchiveBinaryTests(unittest.TestCase):
    header = '''Mach header
      magic cputype cpusubtype  caps    filetype ncmds sizeofcmds      flags
MH_MAGIC_64   ARM64        ALL  0x00     EXECUTE    14        680   NOUNDEFS DYLDLINK TWOLEVEL PIE
'''
    report = '''Mural [arm64]:
    -platform:
        platform     minOS      sdk
             iOS     17.0       18.5
    -linked_dylibs:
        attributes     load path
                       /System/Library/Frameworks/Foundation.framework/Foundation
        weak-link      /System/Library/Frameworks/Translation.framework/Translation
    '''

    def test_device_archive_with_optional_translation_framework(self):
        self.assertEqual(archive_check.binary_errors(self.report), [])

    def test_headers_must_describe_unique_executables_including_generic_arm64(self):
        self.assertEqual(archive_check.executable_slices(self.header), ['arm64'])
        arm64e = self.header.replace(' ALL ', ' E ')
        self.assertEqual(archive_check.executable_slices(arm64e + self.header), ['arm64e', 'arm64'])
        for report in ('', 'not Mach-O', arm64e, self.header + self.header, self.header + 'Mach header',
                       self.header + self.header.replace('ARM64', 'X86_64'), self.header.replace('EXECUTE', 'DYLIB'),
                       self.header.replace('EXECUTE', 'OBJECT'), self.header.replace('MH_MAGIC_64', 'MH_MAGIC')):
            with self.subTest(report=report), self.assertRaises(ValueError):
                archive_check.executable_slices(report)
        self.assertTrue(archive_check.binary_errors(self.report + self.report.replace('[arm64]', '[arm64e]')))

    @unittest.skipUnless(sys.platform == 'darwin', 'Requires Xcode device and simulator SDKs')
    def test_xcode_identifies_linked_device_and_arm64_simulator_executables_separately(self):
        with tempfile.TemporaryDirectory() as tmp:
            for sdk, target in [('iphoneos', 'arm64-apple-ios17.0'), ('iphonesimulator', 'arm64-apple-ios17.0-simulator')]:
                binary = Path(tmp) / sdk
                source = Path(tmp) / 'main.c'
                source.write_text('int main(void) { return 0; }', encoding='utf-8')
                obj = Path(tmp) / f'{sdk}.o'
                driver = ['xcrun', '--sdk', sdk, 'clang', '-target', target]
                subprocess.run([*driver, '-g', '-c', source, '-o', obj], check=True)
                subprocess.run([*driver, obj, '-o', binary], check=True)
                headers = subprocess.check_output(['xcrun', 'otool', '-arch', 'all', '-hv', binary], text=True)
                self.assertEqual(archive_check.executable_slices(headers), ['arm64'])
                report = subprocess.check_output(['xcrun', 'dyld_info', '-arch', 'arm64', '-platform', '-linked_dylibs', binary], text=True)
                errors = archive_check.binary_errors(report)
                self.assertTrue(any('weak-linked' in error for error in errors))
                self.assertEqual(any('simulator binaries' in error for error in errors), sdk == 'iphonesimulator')
                if sdk == 'iphoneos':
                    symbols = Path(tmp) / 'dSYMs/Mural.app.dSYM'
                    symbols.parent.mkdir()
                    app_binary = Path(tmp) / 'Mural'
                    binary.rename(app_binary)
                    subprocess.run(['xcrun', 'dsymutil', app_binary, '-o', symbols], check=True)
                    archive_check.verify_archive_symbols(Path(tmp), app_binary, ['arm64'])

    def test_strong_or_missing_framework_fails_even_with_correct_platform(self):
        for report in (self.report.replace('weak-link', '         '), self.report.replace('Translation.framework', 'Other.framework')):
            with self.subTest(report=report):
                self.assertTrue(any('weak-linked' in error for error in archive_check.binary_errors(report)))

    def test_simulator_wrong_architecture_or_deployment_drift_cannot_pass(self):
        for before, after in [('iOS ', 'iOS-simulator '), ('[arm64]', '[x86_64]'), ('17.0 ', '17.4 '), ('18.5', '16.4')]:
            with self.subTest(after=after):
                self.assertTrue(archive_check.binary_errors(self.report.replace(before, after)))
        for sdk in ('17.0', '18.5', '26.1'):
            with self.subTest(sdk=sdk):
                self.assertEqual(archive_check.binary_errors(self.report.replace('18.5', sdk)), [])

    def test_unrecognized_diagnostics_fail_closed(self):
        self.assertTrue(archive_check.binary_errors('not a Mach-O'))

    @unittest.skipUnless(sys.platform == 'win32', 'Windows LLVM cross-link test')
    def test_llvm_linked_device_simulator_universal_and_nonexecutable_headers(self):
        tool_dir = Path(os.environ.get('ProgramFiles', 'C:/Program Files')) / 'LLVM/bin'
        def tool(name):
            found = shutil.which(name) or tool_dir / (name + '.exe')
            if not Path(found).is_file():
                self.skipTest(f'Requires local LLVM {name}')
            return str(found)
        clang, linker, inspector = map(tool, ['clang', 'ld64.lld', 'llvm-objdump'])
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            def headers(path, arch='all'):
                return subprocess.check_output([inspector, '--macho', '--arch=' + arch, '--private-header', path], text=True)
            images = []
            for arch, platform, target in [('arm64', 'ios', 'arm64-apple-ios17.0'), ('x86_64', 'ios-simulator', 'x86_64-apple-ios17.0-simulator')]:
                obj = root / (arch + '.o')
                image = root / arch
                subprocess.run([clang, '-target', target, '-x', 'c', '-c', '-', '-o', obj], input='int main(void) { return 0; }', text=True, check=True)
                subprocess.run([linker, '-arch', arch, '-platform_version', platform, '17.0', '26.1', '-e', '_main', '-o', image, obj], check=True)
                images.append(image.read_bytes())
                if arch == 'arm64':
                    self.assertEqual(archive_check.executable_slices(headers(image)), ['arm64'])
                    with self.assertRaises(ValueError):
                        archive_check.executable_slices(headers(obj))
            alignment = 1 << 14
            universal = bytearray(struct.pack('>II', 0xcafebabe, len(images)))
            offset = alignment
            payload = bytearray()
            for image in images:
                universal.extend(struct.pack('>IIIII', *struct.unpack_from('<II', image, 4), offset, len(image), 14))
                padded = (len(image) + alignment - 1) // alignment * alignment
                payload.extend(image.ljust(padded, b'\0'))
                offset += padded
            mixed = root / 'mixed'
            mixed.write_bytes(universal.ljust(alignment, b'\0') + payload)
            self.assertEqual(archive_check.executable_slices(headers(mixed, 'arm64')), ['arm64'])
            with self.assertRaisesRegex(ValueError, '64-bit ARM executable'):
                archive_check.executable_slices(headers(mixed))


class ArchiveSymbolTests(unittest.TestCase):
    uuid = '46F432E0-350C-4B39-B242-4B680F54CF7A'
    other = 'AD7C3469-A766-4630-A26D-F351445C4EEC'
    layout = ArchiveBinaryTests.header.replace('EXECUTE', 'DSYM') + '''
Section
  sectname __debug_info
   segname __DWARF
      addr 0x0000000000000000
      size 0x0000000000000032
    offset 4096
'''

    def test_missing_dsym_stops_before_tool_invocation(self):
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(subprocess, 'run') as run:
            with self.assertRaisesRegex(ValueError, 'Missing Mural.app.dSYM'):
                archive_check.verify_archive_symbols(Path(tmp), Path(tmp) / 'Mural', ['arm64'])
            run.assert_not_called()

    def test_symbols_match_by_arch_not_order_and_include_debug_info_in_every_slice(self):
        arm = f'UUID: {self.uuid} (arm64) /App archive/Mural'
        enhanced = f'UUID: {self.other} (arm64e) /App archive/Mural'
        both = arm + '\n' + enhanced
        matching = enhanced + '\n' + arm
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            symbols = root / 'dSYMs/Mural.app.dSYM/Contents/Resources/DWARF/Mural'
            symbols.parent.mkdir(parents=True)
            symbols.touch()
            for output, layout, error in [
                (matching, self.layout, None),
                (arm, self.layout, 'UUIDs must match'),
                (matching.replace(self.uuid, self.other), self.layout, 'UUIDs must match'),
                (matching + '\n' + arm, self.layout, 'duplicate slice'),
                (matching.replace(self.uuid, '0' * 8 + '-0000-0000-0000-' + '0' * 12), self.layout, 'Invalid'),
                ('', self.layout, 'Missing Mach-O UUIDs'),
                (matching, self.layout.replace('DSYM', 'EXECUTE'), 'arm64e: .*DWARF'),
                (matching, self.layout.replace('__debug_info', '__debug_line'), 'arm64e: .*DWARF'),
                (matching, self.layout.replace('0032', '0000'), 'arm64e: .*DWARF'),
            ]:
                reports = [both, output, self.layout, layout]
                with self.subTest(error=error, output=output, layout=layout), mock.patch.object(subprocess, 'run', side_effect=[mock.Mock(stdout=text) for text in reports]) as run:
                    if error:
                        with self.assertRaisesRegex(ValueError, error):
                            archive_check.verify_archive_symbols(root, root / 'Mural', ['arm64', 'arm64e'])
                    else:
                        archive_check.verify_archive_symbols(root, root / 'Mural', ['arm64', 'arm64e'])
                        commands = [call.args[0] for call in run.call_args_list]
                        self.assertEqual(commands[:2], [['xcrun', 'dwarfdump', '--uuid', str(path)] for path in (root / 'Mural', symbols)])
                        self.assertEqual([cmd[3] for cmd in commands[2:]], ['arm64', 'arm64e'])


class SubmissionIdentityTests(unittest.TestCase):
    team = 'A123456789'
    bundle = 'org.publisher.mural'

    def test_invalid_or_placeholder_expected_identity_never_becomes_a_requirement(self):
        for team, bundle in [(None, self.bundle), (self.team, None), ('YOUR_TEAM_ID', self.bundle),
                             (self.team, 'com.example.mural'), ('A12345678"', self.bundle),
                             (self.team, self.bundle + '" or anchor apple')]:
            with self.subTest(team=team, bundle=bundle), self.assertRaises(ValueError):
                archive_check.submission_requirement(team, bundle)

    def test_plist_bundle_must_match_the_independently_selected_store_app(self):
        with tempfile.TemporaryDirectory() as tmp:
            app = Path(tmp)
            (app / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': 'org.publisher.other'}))
            with mock.patch.object(subprocess, 'run') as run, self.assertRaisesRegex(ValueError, 'CFBundleIdentifier'):
                archive_check.verify_submission_identity(app, self.team, self.bundle)
            run.assert_not_called()

    def test_apple_requirement_failure_stops_before_reading_entitlements(self):
        with tempfile.TemporaryDirectory() as tmp:
            app = Path(tmp)
            (app / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': self.bundle}))
            with mock.patch.object(subprocess, 'run', side_effect=[None, subprocess.CalledProcessError(3, 'codesign')]) as run:
                with self.assertRaises(subprocess.CalledProcessError):
                    archive_check.verify_submission_identity(app, self.team, self.bundle)
                self.assertEqual(run.call_count, 2)

    def test_signed_app_identifier_can_use_legacy_prefix_but_not_another_bundle_or_team(self):
        valid = {'com.apple.developer.team-identifier': self.team, 'application-identifier': 'Z987654321.' + self.bundle}
        with tempfile.TemporaryDirectory() as tmp:
            app = Path(tmp)
            (app / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': self.bundle}))
            for entitlements in [valid, {}, dict(valid, **{'com.apple.developer.team-identifier': 'Z987654321'}),
                                 dict(valid, **{'application-identifier': 'Z987654321.extra.' + self.bundle}),
                                 dict(valid, **{'application-identifier': 'Z987654321.*'})]:
                with self.subTest(entitlements=entitlements), mock.patch.object(subprocess, 'run') as run:
                    run.return_value.stdout = plistlib.dumps(entitlements)
                    if entitlements != valid:
                        with self.assertRaisesRegex(ValueError, 'entitlement'):
                            archive_check.verify_submission_identity(app, self.team, self.bundle)
                        continue
                    archive_check.verify_submission_identity(app, self.team, self.bundle)
                    commands = [call.args[0] for call in run.call_args_list]
                    self.assertIn('--deep', commands[0])
                    rule = next(arg for arg in commands[1] if isinstance(arg, str) and arg.startswith('-R='))
                    self.assertIn('anchor apple generic', rule)
                    self.assertIn('certificate leaf[subject.OU] = "' + self.team + '"', rule)
                    self.assertIn('identifier "' + self.bundle + '"', rule)
                    self.assertNotIn('--deep', commands[1])
                    self.assertTrue(all(call.kwargs['check'] for call in run.call_args_list))

    @unittest.skipUnless(sys.platform == 'darwin', 'Requires Apple codesign and csreq')
    def test_apple_tools_compile_the_rule_and_reject_an_intact_ad_hoc_signature(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / 'Mural'
            shutil.copyfile('/usr/bin/true', binary)
            binary.chmod(0o755)
            requirement = archive_check.submission_requirement(self.team, self.bundle)
            subprocess.run(['/usr/bin/csreq', '-r', '=' + requirement, '-b', Path(tmp) / 'req.bin'], check=True)
            subprocess.run(['/usr/bin/codesign', '--force', '--sign', '-', '--identifier', self.bundle, binary], check=True)
            subprocess.run(['/usr/bin/codesign', '--verify', '--strict', binary], check=True)
            result = subprocess.run(['/usr/bin/codesign', '--verify', '--strict', '-R=' + requirement, binary], capture_output=True)
            self.assertNotEqual(result.returncode, 0)

from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts'))
import sign_for_sideload as signer


class SideloadEntitlementTests(unittest.TestCase):
    bundle = 'com.example.mural'

    def make_app(self, folder, info):
        app = Path(folder) / 'Mural.app'
        app.mkdir()
        with (app / 'Info.plist').open('wb') as stream:
            plistlib.dump(info, stream)
        return app

    def test_keychain_group_follows_the_built_bundle_identifier(self):
        self.assertEqual(signer.sideload_entitlements(self.bundle),
                         {'application-identifier': self.bundle, 'keychain-access-groups': [self.bundle]})

    def test_unresolved_or_missing_bundle_identifier_is_rejected(self):
        for value in (None, '', 'mural', '$(MURAL_BUNDLE_ID)', 'com.example.mural ', 'com..mural', ['com.example.mural']):
            with self.subTest(value=value), self.assertRaises(ValueError):
                signer.sideload_entitlements(value)

    def test_signing_requests_only_keychain_access_without_a_certificate(self):
        with tempfile.TemporaryDirectory() as tmp:
            app = self.make_app(tmp, {'CFBundleIdentifier': self.bundle})
            requested = {}

            def run(command, **options):
                if '--sign' in command:
                    self.assertEqual(command[command.index('--sign') + 1], '-')
                    with open(command[command.index('--entitlements') + 1], 'rb') as stream:
                        requested.update(plistlib.load(stream))
                result = mock.Mock()
                result.stdout = plistlib.dumps(requested)
                return result

            with mock.patch.object(subprocess, 'run', side_effect=run) as tool:
                granted = signer.sign_for_sideload(app)
            self.assertEqual(granted, signer.sideload_entitlements(self.bundle))
            self.assertEqual(requested, granted)
            self.assertTrue(all(call.kwargs['check'] for call in tool.call_args_list))
            self.assertEqual([call.args[0][1] for call in tool.call_args_list], ['--force', '--verify', '--display'])

    def test_signature_that_lost_or_gained_entitlements_fails(self):
        expected = signer.sideload_entitlements(self.bundle)
        for embedded in ({}, {'application-identifier': self.bundle}, dict(expected, **{'get-task-allow': True}),
                         dict(expected, **{'keychain-access-groups': ['com.example.other']})):
            with self.subTest(embedded=embedded), tempfile.TemporaryDirectory() as tmp:
                app = self.make_app(tmp, {'CFBundleIdentifier': self.bundle})
                with mock.patch.object(subprocess, 'run') as tool:
                    tool.return_value.stdout = plistlib.dumps(embedded)
                    with self.assertRaises(ValueError):
                        signer.sign_for_sideload(app)

    def test_app_without_bundle_identifier_is_not_signed(self):
        with tempfile.TemporaryDirectory() as tmp:
            app = self.make_app(tmp, {'CFBundleName': 'Mural'})
            with mock.patch.object(subprocess, 'run') as tool, self.assertRaises(ValueError):
                signer.sign_for_sideload(app)
            tool.assert_not_called()

    @unittest.skipUnless(sys.platform == 'darwin', 'Requires Apple codesign')
    def test_apple_codesign_embeds_exactly_the_requested_entitlements(self):
        with tempfile.TemporaryDirectory() as tmp:
            app = self.make_app(tmp, {'CFBundleIdentifier': self.bundle, 'CFBundleExecutable': 'Mural',
                                      'CFBundlePackageType': 'APPL'})
            shutil.copyfile('/usr/bin/true', app / 'Mural')
            (app / 'Mural').chmod(0o755)
            self.assertEqual(signer.sign_for_sideload(app), signer.sideload_entitlements(self.bundle))
            self.assertEqual(signer.embedded_entitlements(app), signer.sideload_entitlements(self.bundle))


if __name__ == '__main__':
    unittest.main()

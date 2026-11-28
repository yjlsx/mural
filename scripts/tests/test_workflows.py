from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[2]
WORKFLOWS = ("build-ipa.yml", "checks.yml")


class WorkflowTests(unittest.TestCase):
    def test_github_actions_are_pinned_to_full_commit_hashes(self):
        for name in WORKFLOWS:
            content = (ROOT / ".github" / "workflows" / name).read_text(encoding="utf-8")
            actions = re.findall(
                r"^\s*(?:-\s*)?uses:\s*(actions/\S+)\s*$",
                content,
                re.MULTILINE,
            )
            if name == 'checks.yml':
                self.assertTrue(actions, name)
            for action in actions:
                with self.subTest(workflow=name, action=action):
                    self.assertRegex(action, r"^actions/[^@]+@[0-9a-f]{40}$")

    def test_ipa_dispatch_runs_a_dedicated_macos_packaging_job(self):
        caller = (ROOT / '.github/workflows/build-ipa.yml').read_text(encoding='utf-8')
        self.assertIn('workflow_dispatch:', caller)
        self.assertIn('runs-on: macos-26', caller)
        self.assertIn('timeout-minutes: 40', caller)
        self.assertNotIn('uses: ./.github/workflows/checks.yml', caller)
        self.assertIn("swift test --package-path apps/ios", caller)
        self.assertIn("xcodebuild -project apps/ios/Mural.xcodeproj -scheme Mural -configuration Release", caller)
        self.assertIn("python3 scripts/check_archive.py \"$CHECK_ARCHIVE\"", caller)
        self.assertIn('python3 scripts/sign_for_sideload.py "$CHECK_ARCHIVE/Products/Applications/Mural.app"', caller)
        self.assertIn('python3 "$GITHUB_WORKSPACE/scripts/check_ipa.py" Mural-unsigned.ipa', caller)
        self.assertIn('name: Mural-unsigned-IPA-${{ github.sha }}-${{ github.run_attempt }}', caller)
        self.assertNotRegex(caller, r'(?i)secrets\.|\.p12|mobileprovision|security import')

    def test_packaging_is_opt_in_and_uses_the_archive_that_passed_checks(self):
        checks = (ROOT / '.github/workflows/checks.yml').read_text(encoding='utf-8')
        self.assertRegex(checks, r'workflow_call:\s+inputs:\s+package_unsigned_ipa:\s+[^\n]+\s+type: boolean\s+default: false')
        self.assertIn('group: checks-${{ github.workflow }}-${{ github.ref }}', checks)
        markers = [
            'python3 scripts/generate_project.py', 'git diff --exit-code -- apps/ios/Mural.xcodeproj',
            'swift test --package-path apps/ios', 'echo "device_id=$DEVICE_ID" >> "$GITHUB_OUTPUT"',
            '-destination "platform=iOS Simulator,id=$DEVICE_ID,arch=$HOST_ARCH"', '-resultBundlePath "$RUNNER_TEMP/Mural-Simulator.xcresult"',
            'EXPECTED_DEVICE_ID: ${{ steps.native_tests.outputs.device_id }}',
            'python3 scripts/check_conversation_results.py --device-id "$EXPECTED_DEVICE_ID"', '-archivePath "$CHECK_ARCHIVE"',
            'python3 scripts/check_archive.py "$CHECK_ARCHIVE"',
            'ditto "$CHECK_ARCHIVE/Products/Applications/Mural.app"', '/usr/bin/unzip -t Mural-unsigned.ipa',
            'python3 "$GITHUB_WORKSPACE/scripts/check_ipa.py" Mural-unsigned.ipa "$GITHUB_WORKSPACE/$CHECK_ARCHIVE"',
            'shasum -a 256 Mural-unsigned.ipa',
            'name: Mural-unsigned-IPA-${{ github.sha }}-${{ github.run_attempt }}',
        ]
        positions = [checks.index(marker) for marker in markers]
        self.assertEqual(positions, sorted(positions))
        self.assertNotRegex(checks, r'(?m)^\s+continue-on-error:\s*true')
        steps = re.split(r'(?m)^      - ', checks)
        for marker in [markers[-3], markers[-1]]:
            step = next(step for step in steps if marker in step)
            self.assertIn('if: ${{ success() && inputs.package_unsigned_ipa }}', step)

    def test_symbol_artifact_is_private_separate_and_taken_from_validated_archive(self):
        checks = (ROOT / '.github/workflows/checks.yml').read_text(encoding='utf-8')
        steps = re.split(r'(?m)^      - ', checks)
        packaging, upload = [step for step in steps if 'Mural.app.dSYM.zip' in step]
        for step in (packaging, upload):
            self.assertIn('if: ${{ success() && inputs.package_unsigned_ipa && github.event.repository.private }}', step)
        self.assertIn('"$CHECK_ARCHIVE/dSYMs/Mural.app.dSYM"', packaging)
        self.assertIn('mural-symbols-${{ github.sha }}-${{ github.run_attempt }}', upload)
        self.assertLess(checks.index('python3 scripts/check_archive.py'), checks.index(packaging))
        self.assertLess(checks.index(packaging), checks.index(upload))

    def test_keychain_entitlements_are_embedded_after_checks_and_rechecked_before_packaging(self):
        checks = (ROOT / '.github/workflows/checks.yml').read_text(encoding='utf-8')
        steps = re.split(r'(?m)^      - ', checks)
        signing, = [step for step in steps if 'scripts/sign_for_sideload.py' in step]
        self.assertIn('if: ${{ success() && inputs.package_unsigned_ipa }}', signing)
        command = 'python3 scripts/sign_for_sideload.py "$CHECK_ARCHIVE/Products/Applications/Mural.app"'
        recheck = 'python3 scripts/check_archive.py "$CHECK_ARCHIVE"'
        self.assertLess(signing.index(command), signing.index(recheck))
        self.assertLess(checks.index('CODE_SIGNING_ALLOWED=NO archive'), checks.index(command))
        self.assertLess(checks.index(recheck), checks.index(command))
        self.assertLess(checks.index(command), checks.index('ditto "$CHECK_ARCHIVE/Products/Applications/Mural.app"'))
        self.assertNotRegex(checks, r'(?i)secrets\.|\.p12|mobileprovision|security import')

    def test_build_and_test_commands_report_their_failures_on_the_run_summary(self):
        checks = (ROOT / '.github/workflows/checks.yml').read_text(encoding='utf-8')
        joined = re.sub(r'-- \\\n\s+', '-- ', checks)
        reported = [
            "python3 scripts/report_failures.py --label 'Swift Core tests' -- swift test --package-path apps/ios",
            "python3 scripts/report_failures.py --label 'Simulator build' -- xcodebuild \\",
            "python3 scripts/report_failures.py --label 'Native and UI tests' -- xcodebuild \\",
            "python3 scripts/report_failures.py --label 'Required scenarios' -- python3 scripts/check_conversation_results.py",
            "python3 scripts/report_failures.py --label 'Release archive' -- xcodebuild -project",
            "python3 scripts/report_failures.py --label 'Release archive layout' -- python3 scripts/check_archive.py",
            "python3 scripts/report_failures.py --label 'Sideload signing' -- python3 scripts/sign_for_sideload.py",
            "python3 scripts/report_failures.py --label 'Signed archive layout' -- python3 scripts/check_archive.py",
            'python3 "$GITHUB_WORKSPACE/scripts/report_failures.py" --label \'IPA contents\' -- python3 "$GITHUB_WORKSPACE/scripts/check_ipa.py"',
        ]
        for command in reported:
            with self.subTest(command=command):
                self.assertEqual(joined.count(command), 1)
        self.assertEqual(len(re.findall(r'xcodebuild (?:\\|-project)', joined)), 3)
        self.assertEqual(len(re.findall(r'scripts/check_\w+\.py"? ', joined)), 4)


if __name__ == "__main__":
    unittest.main()

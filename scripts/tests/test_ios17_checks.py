import contextlib
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

with patch.object(sys, 'path', [str(Path(__file__).resolve().parents[1]), *sys.path]):
    import run_ios17_checks as runner


class IOS17ChecksTests(unittest.TestCase):
    def setUp(self):
        stack = contextlib.ExitStack()
        self.addCleanup(stack.close)
        root = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        stack.enter_context(patch.object(runner, 'ROOT', root))
        self.output = stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
        self.device = stack.enter_context(patch.object(runner, 'available_iphone', return_value='fixture-17'))
        self.build = stack.enter_context(patch.object(subprocess, 'run'))
        self.report = stack.enter_context(patch.object(subprocess, 'check_output'))
        self.bundles = [
            {'name': bundle, 'nodeType': kind, 'children': [
                {'nodeType': 'Test Case', 'nodeIdentifier': case, 'result': 'Passed'} for case in cases
            ]} for bundle, kind, cases in runner.IOS17_BUNDLES
        ]
        self.destination = {'deviceId': 'fixture-17', 'modelName': 'iPhone 15', 'platform': 'iOS Simulator', 'osVersion': '17.5.1'}
        self.report.side_effect = lambda *_: json.dumps({'devices': [self.destination], 'testNodes': [
            {'nodeType': 'Test Plan', 'result': 'Passed', 'children': self.bundles}
        ]})

    def test_runs_only_required_cases_on_ios17_and_reads_each_fresh_result(self):
        expected = {f'-only-testing:{bundle}/{case[:-2]}' for bundle, _, cases in runner.IOS17_BUNDLES for case in cases}
        paths = set()
        for _ in range(2):
            runner.run()
            self.device.assert_called_with((17, 0), ios_major=17)
            command, = self.build.call_args.args
            self.assertTrue(self.build.call_args.kwargs['check'])
            self.assertEqual(command[command.index('-destination') + 1], 'platform=iOS Simulator,id=fixture-17')
            self.assertEqual({arg for arg in command if arg.startswith('-only-testing:')}, expected)
            result = command[command.index('-resultBundlePath') + 1]
            paths.add(result)
            self.report.assert_called_with(['xcrun', 'xcresulttool', 'get', 'test-results', 'tests', '--path', result])
        self.assertEqual(len(paths), 2)
        self.assertIn('passed on iOS 17.5.1 Simulator', self.output.getvalue())

    def test_matching_udid_and_passing_cases_cannot_substitute_another_ios_major(self):
        for version in ['16.6', '18.0', '26.1']:
            self.destination['osVersion'] = version
            with self.subTest(version=version), self.assertRaisesRegex(ValueError, 'Expected iOS 17.x'):
                runner.run()
        self.assertNotIn('passed on', self.output.getvalue())

    def test_passed_plan_with_skipped_or_missing_setup_case_is_rejected(self):
        cases = self.bundles[0]['children']
        setup = next(case for case in cases if '/testIOS17' in case['nodeIdentifier'])
        setup['result'] = 'Skipped'
        with self.assertRaisesRegex(ValueError, 'testIOS17.*Skipped'):
            runner.run()
        cases.remove(setup)
        with self.assertRaisesRegex(ValueError, 'Missing: .*testIOS17'):
            runner.run()

    def test_all_cases_passing_on_another_simulator_do_not_verify_the_selected_runtime(self):
        self.device.return_value = 'actual-ios17-device'
        with self.assertRaisesRegex(ValueError, 'selected simulator: actual-ios17-device'):
            runner.run()

    def test_missing_runtime_or_failed_build_cannot_verify_an_old_report(self):
        self.device.side_effect = ValueError('No available iPhone simulator on iOS 17.x')
        with self.assertRaisesRegex(ValueError, 'iOS 17'):
            runner.run()
        self.build.assert_not_called()
        self.device.side_effect = None
        self.build.side_effect = subprocess.CalledProcessError(65, 'xcodebuild')
        with self.assertRaises(subprocess.CalledProcessError):
            runner.run()
        self.report.assert_not_called()

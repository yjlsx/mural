import copy
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import unittest


SPEC = importlib.util.spec_from_file_location('check_conversation_results', Path(__file__).resolve().parents[1] / 'check_conversation_results.py')
checker = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(checker)


class ConversationResultTests(unittest.TestCase):
    def setUp(self):
        self.cases = [{'nodeType': 'Test Case', 'nodeIdentifier': identifier, 'result': 'Passed'}
                      for identifier in checker.UI_CASES]
        self.bundle = {'nodeType': 'UI test bundle', 'name': 'MuralUITests', 'children': [
            {'nodeType': 'Test Suite', 'name': 'SpokenConversationTests', 'children': self.cases}
        ]}
        self.native_cases = [{'nodeType': 'Test Case', 'nodeIdentifier': identifier, 'result': 'Passed'}
                             for identifier in checker.LIFECYCLE_CASES + checker.UPGRADE_CASES]
        self.native = {'nodeType': 'Unit test bundle', 'name': 'MuralTests', 'children': self.native_cases}
        self.plan = {'nodeType': 'Test Plan', 'result': 'Passed', 'children': [self.bundle, self.native]}
        self.device = {'deviceId': 'SELECTED', 'deviceName': 'Renamed QA phone', 'platform': 'iOS Simulator',
                       'modelName': 'iPhone 15', 'osVersion': '26.1'}
        self.report = {'devices': [self.device], 'testNodes': [self.plan]}

    def test_all_required_cases_ran(self):
        self.assertEqual(checker.verify(self.report), [])

    def test_passing_cases_must_come_from_the_single_requested_simulator(self):
        for devices in (None, [], [{}], [{'deviceId': 'other'}], [{'deviceId': 'selected'}, {'deviceId': 'other'}]):
            with self.subTest(devices=devices):
                self.report['devices'] = devices
                self.assertTrue(checker.verify(self.report, expected_device='selected'))
        self.report['devices'] = [self.device]
        self.assertEqual(checker.verify(self.report, expected_device='selected'), [])

    def test_device_name_cannot_override_model_or_platform(self):
        for field, value in [('platform', 'iOS'), ('modelName', 'iPad Pro'), ('platform', None), ('modelName', None)]:
            with self.subTest(field=field, value=value):
                self.report['devices'] = [dict(self.device, deviceName='iPhone 15', **{field: value})]
                self.assertTrue(checker.verify(self.report, expected_device='selected'))

    def test_current_runtime_cli_checks_numeric_version_and_reports_actual_minor(self):
        for version, expected in [('17.5', False), ('18.0', True), ('18.5', True), ('26.1', True), ('26.10.2', True), ('27.0', True)]:
            with self.subTest(version=version):
                self.device['osVersion'] = version
                result = subprocess.run([sys.executable, checker.__file__, '--device-id', 'selected'],
                                        input=json.dumps(self.report), capture_output=True, text=True)
                self.assertEqual(result.returncode, 0 if expected else 1)
                self.assertIn(f'iOS {version}', result.stdout if expected else result.stderr)
                if not expected:
                    self.assertEqual(result.stdout, '')

    def test_unknown_runtime_cannot_support_either_gate(self):
        for version in [None, True, 26.1, '26', '17.5 beta', '26.1.2.3']:
            self.device['osVersion'] = version
            for ios17 in [True, False]:
                with self.subTest(version=version, ios17=ios17):
                    self.assertIn('Missing or invalid simulator osVersion in report',
                                  checker.verify(self.report, ios17=ios17, expected_device='selected'))

    def test_ui_only_pass_is_not_a_release_gate(self):
        self.plan['children'].remove(self.native)
        self.assertEqual(checker.verify(self.report), ['Missing MuralTests Unit test bundle'])

    def test_old_report_without_upgrade_evidence_cannot_pass(self):
        self.native_cases[:] = [case for case in self.native_cases if case['nodeIdentifier'] not in checker.UPGRADE_CASES]
        self.assertEqual(checker.verify(self.report), [f'Missing: {case}' for case in checker.UPGRADE_CASES])

    def test_native_case_in_ui_target_cannot_mask_a_skipped_or_missing_run(self):
        missing = self.native_cases.pop()
        self.cases.append(missing)
        self.native_cases[0]['result'] = 'Skipped'
        errors = checker.verify(self.report)
        self.assertIn(f"Missing: {missing['nodeIdentifier']}", errors)
        self.assertIn(f"{self.native_cases[0]['nodeIdentifier']}: Skipped", errors)

    def test_passing_plan_with_missing_or_skipped_scenario_fails(self):
        skipped = self.cases[0]
        skipped['result'] = 'Skipped'
        missing = self.cases.pop()
        errors = checker.verify(self.report)
        self.assertIn(f"Missing: {missing['nodeIdentifier']}", errors)
        self.assertIn(f"{skipped['nodeIdentifier']}: Skipped", errors)

    def test_same_identifier_in_another_target_does_not_count(self):
        other = copy.deepcopy(self.bundle)
        other['nodeType'] = 'Unit test bundle'
        self.plan['children'].append(other)
        missing = self.cases.pop()
        self.assertEqual(checker.verify(self.report), [f"Missing: {missing['nodeIdentifier']}"])
        self.bundle['name'] = 'OtherUITests'
        self.assertIn('Missing MuralUITests UI test bundle', checker.verify(self.report))

    def test_retries_or_duplicate_results_do_not_hide_failure(self):
        case = self.cases[0]
        case['children'] = [{'nodeType': 'Repetition', 'result': 'Failed'}, {'nodeType': 'Repetition', 'result': 'Passed'}]
        self.assertTrue(checker.verify(self.report))
        del case['children']
        self.cases.append(dict(case, result='Failed'))
        self.assertTrue(checker.verify(self.report))

    def test_unknown_case_outcome_and_failed_plan_are_rejected(self):
        self.plan['result'] = 'Failed'
        del self.cases[1]['result']
        errors = checker.verify(self.report)
        self.assertIn('Test plan did not pass: Failed', errors)
        self.assertIn(f"{self.cases[1]['nodeIdentifier']}: unknown", errors)

    def test_empty_or_unrecognized_report_is_not_evidence(self):
        for report in [None, {}, {'testNodes': []}, {'testNodes': [self.bundle]}]:
            with self.subTest(report=report), self.assertRaises(ValueError):
                checker.verify(report)


if __name__ == '__main__':
    unittest.main()

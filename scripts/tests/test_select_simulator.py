import importlib.util
from pathlib import Path
import unittest


class SimulatorSelectionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        path = Path(__file__).resolve().parents[1] / "select_simulator.py"
        if not path.exists():
            cls.select = None
            return
        spec = importlib.util.spec_from_file_location("select_simulator", path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        cls.select = staticmethod(module.select_iphone)

    def test_chooses_available_iphone_on_supported_runtime(self):
        self.assertIsNotNone(self.select, "Simulator selection has not been implemented")
        devices = {"devices": {
            "com.apple.CoreSimulator.SimRuntime.iOS-18-5": [
                {"name": "iPhone 16", "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-16", "udid": "old", "isAvailable": True}],
            "com.apple.CoreSimulator.SimRuntime.iOS-26-1": [
                {"name": "iPhone 17", "udid": "unavailable", "isAvailable": False},
                {"name": "iPad Pro", "udid": "ipad", "isAvailable": True},
                {"name": "QA phone", "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro", "udid": "valid", "isAvailable": True}],
            "com.apple.CoreSimulator.SimRuntime.tvOS-26-3": [
                {"name": "Apple TV", "udid": "tv", "isAvailable": True}],
        }}
        self.assertEqual(self.select(devices, (26, 1)), "valid")

    def test_name_cannot_substitute_for_iphone_device_type(self):
        for identifier in [None, 'com.apple.CoreSimulator.SimDeviceType.iPad-Pro']:
            device = {'name': 'iPhone QA', 'udid': 'wrong-device', 'isAvailable': True}
            if identifier:
                device['deviceTypeIdentifier'] = identifier
            with self.subTest(identifier=identifier), self.assertRaisesRegex(ValueError, 'No available iPhone'):
                self.select({'devices': {'com.apple.CoreSimulator.SimRuntime.iOS-26-1': [device]}}, (26, 1))

    def test_missing_runtime_is_an_explicit_failure(self):
        self.assertIsNotNone(self.select, "Simulator selection has not been implemented")
        with self.assertRaisesRegex(ValueError, "No available iPhone"):
            self.select({"devices": {}}, (26, 1))

    def test_major_picks_oldest_available_iphone_not_a_newer_major(self):
        def phone(identifier):
            return {"name": "iPhone", "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-15", "udid": identifier, "isAvailable": True}
        prefix = "com.apple.CoreSimulator.SimRuntime.iOS-"
        devices = {
            prefix + "26-1": [phone("new")], prefix + "17-5": [phone("later")],
            prefix + "17-2-1": [phone("oldest")],
            prefix + "17-0": [dict(phone("ipad"), deviceTypeIdentifier="com.apple.CoreSimulator.SimDeviceType.iPad-Air"), dict(phone("offline"), isAvailable=False)],
        }
        self.assertEqual(self.select({"devices": devices}, (17, 0), ios_major=17), "oldest")
        self.assertEqual(self.select({"devices": devices}, (17, 0)), "new")
        del devices[prefix + "17-5"], devices[prefix + "17-2-1"]
        with self.assertRaisesRegex(ValueError, "iOS 17.x"):
            self.select({"devices": devices}, (17, 0), ios_major=17)


if __name__ == "__main__":
    unittest.main()

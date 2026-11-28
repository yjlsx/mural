from pathlib import Path
import plistlib
import re
import unittest


IOS_APP = Path(__file__).resolve().parents[2] / "apps" / "ios" / "App"
IOS_CORE = IOS_APP.parent / "Core"
MANIFEST = IOS_APP / "PrivacyInfo.xcprivacy"
INFO_PLIST = IOS_APP / "Info.plist"
REQUIRED_REASON_APIS = {
    "NSPrivacyAccessedAPICategoryUserDefaults": r"\bUserDefaults\b",
    "NSPrivacyAccessedAPICategoryFileTimestamp": (
        r"\.creationDate\b|\.modificationDate\b|\bcreationDateKey\b|\bcontentModificationDateKey\b|"
        r"\bfileModificationDate\b|\bfileCreationDate\b|\b[fl]?stat\(|\bgetattrlist"
    ),
    "NSPrivacyAccessedAPICategorySystemBootTime": r"\bsystemUptime\b|\bmach_absolute_time\b",
    "NSPrivacyAccessedAPICategoryDiskSpace": (
        r"\bvolumeAvailableCapacity\w*|\bvolumeTotalCapacity\w*|\bsystemFreeSize\b|\bsystemSize\b|\bstatv?fs\("
    ),
    "NSPrivacyAccessedAPICategoryActiveKeyboards": r"\bactiveInputModes\b",
}


class PrivacyManifestTests(unittest.TestCase):
    def test_app_owned_defaults_have_required_reason_declaration(self):
        with MANIFEST.open("rb") as source:
            manifest = plistlib.load(source)
        declarations = [
            item for item in manifest["NSPrivacyAccessedAPITypes"]
            if item["NSPrivacyAccessedAPIType"] == "NSPrivacyAccessedAPICategoryUserDefaults"
        ]
        self.assertEqual(len(declarations), 1, "App-owned UserDefaults use is undeclared")
        self.assertEqual(declarations[0]["NSPrivacyAccessedAPITypeReasons"], ["CA92.1"])

    def test_declared_required_reason_apis_match_the_shipped_sources(self):
        with MANIFEST.open("rb") as source:
            manifest = plistlib.load(source)
        declared = {item["NSPrivacyAccessedAPIType"] for item in manifest["NSPrivacyAccessedAPITypes"]}
        sources = [path for folder in (IOS_APP, IOS_CORE) for path in sorted(folder.rglob("*.swift"))]
        self.assertGreaterEqual(len(sources), 40)
        used = {}
        for path in sources:
            text = path.read_text(encoding="utf-8")
            for category, pattern in REQUIRED_REASON_APIS.items():
                if re.search(pattern, text):
                    used.setdefault(category, path.name)
        self.assertEqual(sorted(used), sorted(declared), used)
        for item in manifest["NSPrivacyAccessedAPITypes"]:
            self.assertTrue(item["NSPrivacyAccessedAPITypeReasons"], item["NSPrivacyAccessedAPIType"])

    def test_manifest_reports_translated_text_but_not_apple_speech_audio(self):
        with MANIFEST.open("rb") as source:
            manifest = plistlib.load(source)
        data_types = {item["NSPrivacyCollectedDataType"] for item in manifest["NSPrivacyCollectedDataTypes"]}
        self.assertNotIn("NSPrivacyCollectedDataTypeAudioData", data_types)
        self.assertIn("NSPrivacyCollectedDataTypeOtherUserContent", data_types)

    def test_speech_and_network_usage_descriptions_are_present(self):
        with INFO_PLIST.open("rb") as source:
            info = plistlib.load(source)
        for key in (
            "NSMicrophoneUsageDescription",
            "NSSpeechRecognitionUsageDescription",
            "NSLocalNetworkUsageDescription",
        ):
            self.assertIsInstance(info.get(key), str)
            self.assertTrue(info[key].strip(), f"Missing iOS usage description: {key}")
        self.assertIn("Apple 服务器", info["NSSpeechRecognitionUsageDescription"])
        self.assertIn("本机翻译模式只使用设备端识别", info["NSSpeechRecognitionUsageDescription"])

    def test_http_transport_exception_is_limited_to_local_networks(self):
        with INFO_PLIST.open("rb") as source:
            info = plistlib.load(source)
        transport_security = info.get("NSAppTransportSecurity", {})
        self.assertIs(transport_security.get("NSAllowsLocalNetworking"), True)
        self.assertIsNot(transport_security.get("NSAllowsArbitraryLoads"), True)


if __name__ == "__main__":
    unittest.main()

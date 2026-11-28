from pathlib import Path
import re
import textwrap
import unittest


ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "apps" / "ios" / "App"


class LicenseNoticeTests(unittest.TestCase):
    def test_the_app_shows_the_repository_license_verbatim(self):
        source = (APP / "LicenseView.swift").read_text(encoding="utf-8")
        literal = re.search(r'static let text = """\n(.*?)\n\s*"""', source, re.S)
        self.assertIsNotNone(literal)
        shown = textwrap.dedent(literal.group(1))
        self.assertNotIn("\\", shown)
        expected = (ROOT / "LICENSE").read_text(encoding="utf-8").replace("\r\n", "\n").strip()
        self.assertEqual(shown, expected)
        self.assertIn("Copyright (c)", shown)
        self.assertIn("Permission is hereby granted", shown)

    def test_the_license_is_reachable_from_settings(self):
        settings = (APP / "SettingsView.swift").read_text(encoding="utf-8")
        self.assertEqual(settings.count('NavigationLink("开源许可") { LicenseView() }'), 1)


if __name__ == "__main__":
    unittest.main()

from pathlib import Path
import re
import unittest

from test_ui_test_references import Catalog, ROOT, swift_literals


APP = ROOT / "App"
HELP = APP / "HelpView.swift"
QUOTED = re.compile(r"(iPhone 的)?「([^「」\n]{1,40})」")


def unknown_names(catalog, source):
    missing = []
    for chunks in swift_literals(source):
        for chunk in chunks:
            for system, quoted in QUOTED.findall(chunk):
                if system:
                    continue
                missing += [part for part in quoted.split(" → ") if not catalog.names(part)]
    return missing


class InAppHelpTests(unittest.TestCase):
    def test_renamed_control_in_the_help_text_is_reported(self):
        catalog = Catalog(['Button("说话 · \\(language)") {}; NavigationLink("隐私与数据") {}; Text("设置")'])
        source = 'let a = "点「说话」，再到「设置 → 隐私与数据」。到 iPhone 的「设置 → 辅助功能」下载。"\nlet b = "点「开始录音」。"'
        self.assertEqual(unknown_names(catalog, source), ["开始录音"])

    def test_help_only_names_things_the_app_shows(self):
        others = [path.read_text(encoding="utf-8") for folder in ("App", "Core")
                  for path in sorted((ROOT / folder).rglob("*.swift")) if path != HELP]
        source = HELP.read_text(encoding="utf-8")
        self.assertGreater(len(QUOTED.findall(source)), 25)
        self.assertEqual(unknown_names(Catalog(others), source), [])

    def test_topics_are_distinct_and_each_has_guidance(self):
        source = HELP.read_text(encoding="utf-8")
        topics = re.findall(r'HelpTopic\(id: "([a-z]+)", title: "([^"]+)", symbol: "[a-z0-9.]+", points: \[\n(.*?)\n        \]\)', source, re.S)
        self.assertGreaterEqual(len(topics), 6)
        self.assertEqual(len({identifier for identifier, _, _ in topics}), len(topics))
        self.assertEqual(len({title for _, title, _ in topics}), len(topics))
        for identifier, _, points in topics:
            lines = [line.strip() for line in points.splitlines()]
            self.assertGreaterEqual(len(lines), 2, identifier)
            for line in lines:
                self.assertRegex(line, r'^"[^"]{12,}",$', identifier)

    def test_help_is_bundled_and_reachable_from_settings(self):
        source = HELP.read_text(encoding="utf-8")
        for forbidden in ("URLSession", "http", "Link(", "WKWebView"):
            self.assertNotIn(forbidden, source)
        settings = (APP / "SettingsView.swift").read_text(encoding="utf-8")
        self.assertEqual(settings.count('NavigationLink("使用帮助") { HelpView() }'), 1)


if __name__ == "__main__":
    unittest.main()

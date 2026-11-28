from pathlib import Path
import re
import unittest


APP = Path(__file__).resolve().parents[2] / "apps" / "ios" / "App"
ICON_LABEL = re.compile(r"(?:label:|Button\(action: \w+\))\s*\{\s*Image\(systemName:")
RAW_TARGET = "frame(minWidth: 44, minHeight: 44)"


def closure(source, start):
    depth = 0
    for index in range(source.index("{", start), len(source)):
        if source[index] == "{":
            depth += 1
        elif source[index] == "}":
            depth -= 1
            if depth == 0:
                return source[start:index + 1]
    raise AssertionError("Unbalanced label closure")


class TouchTargetTests(unittest.TestCase):
    def test_the_shared_icon_target_is_44_points_and_tappable_edge_to_edge(self):
        source = (APP / "TranslationPalette.swift").read_text(encoding="utf-8")
        self.assertIn(f"func muralIconTarget() -> some View {{\n        {RAW_TARGET}.contentShape(Rectangle())", source)

    def test_icon_targets_are_declared_in_one_place(self):
        offenders = [
            path.name for path in sorted(APP.glob("*.swift"))
            if path.name != "TranslationPalette.swift" and RAW_TARGET in path.read_text(encoding="utf-8")
        ]
        self.assertEqual(offenders, [])

    def test_icon_only_buttons_outside_the_navigation_bar_use_the_shared_target(self):
        checked = 0
        offenders = []
        for path in sorted(APP.glob("*.swift")):
            source = path.read_text(encoding="utf-8")
            for match in ICON_LABEL.finditer(source):
                if "ToolbarItem(" in source[max(0, match.start() - 160):match.start()]:
                    continue
                checked += 1
                if "muralIconTarget()" not in closure(source, match.start()):
                    offenders.append(f"{path.name}:{source.count(chr(10), 0, match.start()) + 1}")
        self.assertGreaterEqual(checked, 12)
        self.assertEqual(offenders, [])


if __name__ == "__main__":
    unittest.main()

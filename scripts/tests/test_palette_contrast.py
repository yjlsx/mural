from pathlib import Path
import json
import plistlib
import re
import unittest


ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "apps" / "ios" / "App"
SURFACES = ("cream", "paper", "butter")
SYSTEM_SURFACES = ((0xFFFFFF, 0xF2F2F7), (0x000000, 0x1C1C1E, 0x2C2C2E))


def luminance(rgb):
    channels = [((rgb >> shift) & 255) / 255 for shift in (16, 8, 0)]
    linear = [value / 12.92 if value <= 0.03928 else ((value + 0.055) / 1.055) ** 2.4 for value in channels]
    return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]


def contrast(first, second):
    lighter, darker = sorted((luminance(first), luminance(second)), reverse=True)
    return (lighter + 0.05) / (darker + 0.05)


class PaletteContrastTests(unittest.TestCase):
    def setUp(self):
        source = (APP / "TranslationPalette.swift").read_text(encoding="utf-8")
        self.palette = {
            name: (int(light, 16), int(dark, 16))
            for name, light, dark in re.findall(r"static let (\w+) = adaptive\(0x([0-9A-Fa-f]{6}), 0x([0-9A-Fa-f]{6})\)", source)
        }

    def test_text_colors_stay_readable_on_every_surface(self):
        failures = []
        for text in ("ink", "secondary", "alert"):
            for surface in SURFACES:
                for mode, name in enumerate(("light", "dark")):
                    ratio = contrast(self.palette[text][mode], self.palette[surface][mode])
                    if ratio < 4.5:
                        failures.append(f"{text} on {surface} ({name}): {ratio:.2f}")
        self.assertEqual(failures, [])

    def test_text_colors_stay_readable_on_system_lists_and_forms(self):
        failures = []
        for text in ("ink", "secondary", "alert"):
            for mode, name in enumerate(("light", "dark")):
                for surface in SYSTEM_SURFACES[mode]:
                    ratio = contrast(self.palette[text][mode], surface)
                    if ratio < 4.5:
                        failures.append(f"{text} on {surface:06X} ({name}): {ratio:.2f}")
        self.assertEqual(failures, [])

    def test_supporting_text_uses_the_checked_palette_color(self):
        offenders = [
            f"{path.name}:{number}"
            for path in sorted(APP.glob("*.swift"))
            for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1)
            if re.search(r"foreground(Style|Color)\((Color)?\.(secondary|tertiary|quaternary|gray)\)", line)
        ]
        self.assertEqual(offenders, [])

    def test_primary_action_label_stays_readable(self):
        for mode, name in enumerate(("light", "dark")):
            ratio = contrast(self.palette["actionText"][mode], self.palette["orange"][mode])
            self.assertGreaterEqual(ratio, 4.5, name)

    def test_primary_action_stands_out_from_the_page(self):
        for mode, name in enumerate(("light", "dark")):
            ratio = contrast(self.palette["orange"][mode], self.palette["cream"][mode])
            self.assertGreaterEqual(ratio, 3, name)

    def test_conversation_warnings_use_the_palette(self):
        offenders = [
            f"{path.name}:{number}"
            for path in sorted(APP.glob("*.swift"))
            for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1)
            if re.search(r"foreground(Style|Color)\((Color)?\.red\)|\? \.red :", line)
        ]
        self.assertEqual(offenders, [])

    def test_filled_system_buttons_use_the_readable_action_colors(self):
        offenders = [
            f"{path.name}:{number}"
            for path in sorted(APP.glob("*.swift"))
            for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1)
            if ".borderedProminent" in line and "MuralColor.actionText" not in line
        ]
        self.assertEqual(offenders, [])

    def test_destructive_actions_in_content_use_the_alert_color(self):
        palette = (APP / "TranslationPalette.swift").read_text(encoding="utf-8")
        self.assertRegex(palette, r"func muralDestructiveAction\(\) -> some View \{\s*tint\(MuralColor\.alert\)\s*\}")
        offenders = []
        styled = 0
        for path in sorted(APP.glob("*.swift")):
            lines = path.read_text(encoding="utf-8").splitlines()
            styled += sum(".muralDestructiveAction()" in line for line in lines)
            for index, line in enumerate(lines):
                if "role: .destructive" not in line:
                    continue
                in_dialog = any(re.search(r"\.(alert|confirmationDialog)\(", earlier) for earlier in lines[max(0, index - 3):index + 1])
                in_menu = "Label(" in line and any("Menu {" in earlier for earlier in lines[max(0, index - 10):index])
                if not (in_dialog or in_menu):
                    offenders.append(f"{path.name}:{index + 1}")
        self.assertEqual(offenders, [], "System red is below 4.5:1 on the app surfaces; use muralDestructiveAction() outside system dialogs and menus")
        self.assertGreaterEqual(styled, 5)

    def catalog_color(self, name):
        catalog = json.loads((APP / "Assets.xcassets" / f"{name}.colorset" / "Contents.json").read_text(encoding="utf-8"))
        colors = {}
        for entry in catalog["colors"]:
            mode = "dark" if any(item.get("value") == "dark" for item in entry.get("appearances", [])) else "light"
            parts = entry["color"]["components"]
            colors[mode] = int("".join(parts[channel][2:] for channel in ("red", "green", "blue")), 16)
        return colors.get("light"), colors.get("dark")

    def test_system_accent_matches_the_ink_color_in_both_appearances(self):
        self.assertEqual(self.catalog_color("AccentColor"), self.palette["ink"])

    def test_launch_screen_matches_the_page_background_in_both_appearances(self):
        with (APP / "Info.plist").open("rb") as stream:
            launch = plistlib.load(stream)["UILaunchScreen"]
        self.assertEqual(launch, {"UIColorName": "LaunchBackground"})
        self.assertEqual(self.catalog_color(launch["UIColorName"]), self.palette["cream"])

    def test_app_switcher_cover_matches_the_launch_screen(self):
        source = (APP / "AppSwitcherPrivacy.swift").read_text(encoding="utf-8")
        self.assertIn('backgroundColor = UIColor(named: "LaunchBackground") ?? .systemBackground', source)
        self.assertIn("textColor = .label", source)
        for cream, label in zip(self.palette["cream"], (0x000000, 0xFFFFFF)):
            self.assertGreaterEqual(contrast(label, cream), 4.5)

    def test_lists_and_forms_use_the_app_surfaces(self):
        checked = 0
        for path in sorted(APP.glob("*.swift")):
            source = path.read_text(encoding="utf-8")
            containers = len(re.findall(r"(?<![\w.])(?:List|Form)\s*[({]", source))
            checked += containers
            self.assertEqual(source.count(".muralListSurface()"), containers, path.name)
            if containers:
                self.assertGreaterEqual(source.count(".muralListRows("), containers, path.name)
        self.assertGreaterEqual(checked, 10)
        palette = (APP / "TranslationPalette.swift").read_text(encoding="utf-8")
        self.assertIn("scrollContentBackground(.hidden).background(MuralColor.cream)", palette)
        self.assertIn("func muralListRows(_ fill: Color = MuralColor.paper)", palette)
        for surface in ("cream", "paper"):
            for fill, label in zip(self.palette[surface], (0x000000, 0xFFFFFF)):
                self.assertGreaterEqual(contrast(label, fill), 4.5, surface)

    def test_choice_pages_are_drawn_by_the_app(self):
        for path in sorted(APP.glob("*.swift")):
            self.assertNotIn(".pickerStyle(.navigationLink)", path.read_text(encoding="utf-8"), path.name)
        source = (APP / "RootView.swift").read_text(encoding="utf-8")
        page = source[source.index("private struct MicrophoneLanguageList: View"):]
        for expected in (".muralListSurface()", ".muralListRows()", ".isSelected", "dismiss()"):
            self.assertIn(expected, page)
        self.assertEqual(source.count('.accessibilityIdentifier("microphone-language")'), 1)

    def test_switches_declare_their_on_color(self):
        offenders = []
        for path in sorted(APP.glob("*.swift")):
            lines = path.read_text(encoding="utf-8").splitlines()
            for number, line in enumerate(lines, 1):
                if "Toggle(" in line and ".tint(MuralColor.orange)" not in " ".join(lines[number - 1:number + 1]):
                    offenders.append(f"{path.name}:{number}")
        self.assertEqual(offenders, [])


if __name__ == "__main__":
    unittest.main()

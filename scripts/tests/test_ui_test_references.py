from pathlib import Path
import re
import unittest


REPOSITORY = Path(__file__).resolve().parents[2]
ROOT = REPOSITORY / "apps" / "ios"
GUIDES = ("README.md", "HOW_TO_USE.md", "docs/run-on-iphone.md", "docs/app-store-release.md")
ELEMENTS = "buttons|staticTexts|alerts|navigationBars|switches|textFields|secureTextFields|scrollViews|tabBars"
LITERAL = r'"((?:[^"\\]|\\[^(])*)"'
QUERY = re.compile(rf"\b(?:{ELEMENTS})\[\s*{LITERAL}\s*\]|\bidentifier:\s*{LITERAL}")
TYPED = re.compile(rf"\.typeText\({LITERAL}\)")
TAPPED = re.compile(r"(?:点按|点击|轻点|点)「([^「」\n]{1,40})」")
SHOWN = re.compile(r"(?:提示|显示|出现|看到|读出|听到)「([^「」\n]{1,60})」")
ESCAPES = {"n": "\n", "t": "\t", "r": "\r", "0": "\0"}


def swift_literals(source):
    found = []

    def read(index, closer):
        chunks = [""]
        while not source.startswith(closer, index):
            character = source[index]
            if character != "\\":
                chunks[-1] += character
                index += 1
                continue
            escaped = source[index + 1]
            if escaped == "(":
                depth, index = 1, index + 2
                while depth:
                    if source[index] == '"':
                        inner, index = read(index + 1, '"')
                        found.append(inner)
                        continue
                    depth += {"(": 1, ")": -1}.get(source[index], 0)
                    index += 1
                chunks.append("")
            elif escaped == "u":
                end = source.index("}", index)
                chunks[-1] += chr(int(source[index + 3:end], 16))
                index = end + 1
            else:
                chunks[-1] += ESCAPES.get(escaped, escaped)
                index += 2
        return chunks, index + len(closer)

    index = 0
    while index < len(source):
        if source.startswith("//", index):
            end = source.find("\n", index)
            index = len(source) if end < 0 else end
        elif source.startswith("/*", index):
            index = source.index("*/", index) + 2
        elif source.startswith('#"', index):
            end = source.index('"#', index + 2)
            found.append([source[index + 2:end]])
            index = end + 2
        elif source.startswith('"""', index):
            chunks, index = read(index + 3, '"""')
            found.append(chunks)
        elif source[index] == '"':
            chunks, index = read(index + 1, '"')
            found.append(chunks)
        else:
            index += 1
    return found


def unescape(text):
    return re.sub(r"\\(.)", lambda match: ESCAPES.get(match.group(1), match.group(1)), text)


class Catalog:
    def __init__(self, sources):
        self.fixed = set()
        self.fragments = set()
        self.patterns = []
        for source in sources:
            for chunks in swift_literals(source):
                self.fragments.update(chunk for chunk in chunks if chunk)
                if len(chunks) == 1:
                    self.fixed.add(chunks[0])
                elif sum(map(len, chunks)) >= 2:
                    self.patterns.append(re.compile(".+?".join(map(re.escape, chunks)), re.S))

    def offers(self, text):
        return text in self.fixed or any(pattern.fullmatch(text) for pattern in self.patterns)

    def names(self, text):
        return self.offers(text) or text in self.fragments or any(fragment.startswith(text + " · ") for fragment in self.fragments)

    def shows(self, text):
        return self.names(text) or any(text in fragment for fragment in self.fragments) or any(pattern.search(text) for pattern in self.patterns)


def app_catalog():
    return Catalog(path.read_text(encoding="utf-8") for folder in ("App", "Core") for path in sorted((ROOT / folder).rglob("*.swift")))


def unknown_controls(catalog, name, text):
    return [
        f"{name}:{number}: {label}"
        for number, line in enumerate(text.splitlines(), 1)
        for label in TAPPED.findall(line)
        if not catalog.names(label)
    ]


def unknown_messages(catalog, name, text):
    return [
        f"{name}:{number}: {message}"
        for number, line in enumerate(text.splitlines(), 1)
        for message in SHOWN.findall(line)
        if not catalog.shows(message)
    ]


def unknown_references(catalog, name, source):
    typed = {unescape(match.group(1)) for match in TYPED.finditer(source)}
    missing = []
    for number, line in enumerate(source.splitlines(), 1):
        for match in QUERY.finditer(line):
            text = unescape(match.group(1) if match.group(1) is not None else match.group(2))
            if text not in typed and not catalog.offers(text):
                missing.append(f"{name}:{number}: {text}")
    return missing


class UITestReferenceTests(unittest.TestCase):
    def test_scanner_reads_interpolated_and_nested_literals(self):
        source = 'Text("已删除 \\(count) 条\\(flag ? "收藏" : "记录")。") // "注释"\nlet raw = #"\\b"#'
        self.assertEqual(swift_literals(source), [["收藏"], ["记录"], ["已删除 ", " 条", "。"], ["\\b"]])

    def test_removed_or_reworded_control_is_reported(self):
        catalog = Catalog(['Button("发送测试请求") {}; Text("已删除 \\(count) 条未收藏记录。").accessibilityIdentifier("row-\\(index)")'])
        source = "\n".join([
            'app.buttons["发送测试请求"].tap()',
            'app.staticTexts["已删除 1 条未收藏记录。"].exists',
            'app.buttons["发送测试"].tap()',
            'app.descendants(matching: .any).matching(identifier: "row-3").firstMatch',
            'input.typeText("Good morning"); app.staticTexts["Good morning"].exists',
            'app.staticTexts["已删除全部记录。"].exists',
        ])
        self.assertEqual(unknown_references(catalog, "Case.swift", source), ["Case.swift:3: 发送测试", "Case.swift:6: 已删除全部记录。"])

    def test_every_queried_label_or_identifier_exists_in_the_app(self):
        catalog = app_catalog()
        missing = []
        references = 0
        for path in sorted((ROOT / "UITests").glob("*.swift")):
            source = path.read_text(encoding="utf-8")
            references += len(QUERY.findall(source))
            missing += unknown_references(catalog, path.name, source)
        self.assertGreater(references, 300)
        self.assertEqual(missing, [])

    def test_renamed_button_in_a_guide_is_reported(self):
        catalog = Catalog(['Button("取消等待句尾") {}; Text("说话 · \\(language)"); Button("重试本段") {}'])
        guide = "点「说话」开始。\n等待时点「取消识别」，失败后点击「重试本段」。\n提示「已暂停」只是说明。"
        self.assertEqual(unknown_controls(catalog, "guide.md", guide), ["guide.md:2: 取消识别"])

    def test_guides_only_tell_people_to_tap_buttons_the_app_has(self):
        catalog = app_catalog()
        missing = []
        controls = 0
        for name in GUIDES:
            text = (REPOSITORY / name).read_text(encoding="utf-8")
            controls += len(TAPPED.findall(text))
            missing += unknown_controls(catalog, name, text)
        self.assertGreater(controls, 60)
        self.assertEqual(missing, [])

    def test_reworded_message_in_a_guide_is_reported(self):
        catalog = Catalog(['Text("接口未接受这次请求（HTTP \\(status)），原样重发通常无效。"); Text("已暂停发送，本段不会自动补发。")'])
        guide = "提示「已暂停发送」时可以继续说。\n看到「接口未接受这次请求（HTTP 400），原样重发通常无效。」先核对模型。\n出现「发送已暂停」或显示「接口未接受这次请求（HTTP 400 或 422）」时同理。"
        self.assertEqual(unknown_messages(catalog, "guide.md", guide), ["guide.md:3: 发送已暂停", "guide.md:3: 接口未接受这次请求（HTTP 400 或 422）"])

    def test_guides_only_quote_messages_the_app_shows(self):
        catalog = app_catalog()
        missing = []
        messages = 0
        for name in GUIDES:
            text = (REPOSITORY / name).read_text(encoding="utf-8")
            messages += len(SHOWN.findall(text))
            missing += unknown_messages(catalog, name, text)
        self.assertGreater(messages, 30)
        self.assertEqual(missing, [])


if __name__ == "__main__":
    unittest.main()

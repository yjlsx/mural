from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[2]


class DocumentationLinkTests(unittest.TestCase):
    def test_superseded_release_guides_are_marked_as_historical(self):
        historical_docs = {
            "docs/FINAL_VERIFICATION_REPORT.md": "历史快照",
            "docs/DEPLOYMENT_STATUS.md": "历史快照",
            "docs/implementation-status.md": "已废弃方案",
            "docs/v1.1.0-verification.md": "历史验证清单",
            "docs/v1.1.0-summary.md": "历史总结",
            "docs/quick-mode-ui-changes.md": "已废弃方案",
            "docs/travel-ready-solution.md": "已废弃方案",
            "docs/workers-deployment-guide.md": "已废弃方案",
            "docs/workers-optimization.md": "已废弃方案",
            "docs/translation-acceptance.md": "历史验收清单",
            "workers/DEPLOYMENT.md": "已废弃方案",
            "workers/translation-proxy/README.md": "已废弃方案",
        }
        for path, marker in historical_docs.items():
            with self.subTest(path=path):
                self.assertIn(marker, (ROOT / path).read_text(encoding="utf-8"))

    def test_local_markdown_links_resolve(self):
        markdown_files = [ROOT / "README.md", *((ROOT / "docs").rglob("*.md"))]
        pattern = re.compile(r"\[[^\]]+\]\(([^)#]+)(?:#[^)]+)?\)")

        missing = []
        for document in markdown_files:
            for raw_target in pattern.findall(document.read_text(encoding="utf-8")):
                if "://" in raw_target or raw_target.startswith("mailto:"):
                    continue
                target = (document.parent / raw_target).resolve()
                if not target.exists():
                    missing.append(f"{document.relative_to(ROOT)} -> {raw_target}")

        self.assertEqual(missing, [], "Broken local documentation links: " + "; ".join(missing))


if __name__ == "__main__":
    unittest.main()

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]


class IOSScopeTests(unittest.TestCase):
    def test_app_sources_are_confined_to_ios_tree(self):
        app_roots = [ROOT / "apps" / "ios"]
        source_files = [path for root in app_roots for path in root.rglob("*") if path.is_file()]
        self.assertTrue(source_files)
        forbidden = {"android", "web", "server", "backend", "flutter", "react-native"}
        violations = [
            path.relative_to(ROOT).as_posix()
            for path in source_files
            if any(part.lower() in forbidden for part in path.parts)
        ]
        self.assertEqual(violations, [])

    def test_no_non_ios_app_roots_exist(self):
        apps = ROOT / "apps"
        roots = {path.name.lower() for path in apps.iterdir() if path.is_dir()}
        self.assertEqual(roots, {"ios"})


if __name__ == "__main__":
    unittest.main()

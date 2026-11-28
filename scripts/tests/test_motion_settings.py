from pathlib import Path
import re
import unittest


APP = Path(__file__).resolve().parents[2] / "apps" / "ios" / "App"
MOTION = re.compile(r"\.symbolEffect\(|\.contentTransition\(|withAnimation\(|\.animation\(|\.transition\(|\.repeatForever\(")


class MotionSettingsTests(unittest.TestCase):
    def test_every_animated_file_reads_the_reduce_motion_setting(self):
        animated = [path for path in sorted(APP.glob("*.swift")) if MOTION.search(path.read_text(encoding="utf-8"))]
        self.assertTrue(animated)
        offenders = [path.name for path in animated if "accessibilityReduceMotion" not in path.read_text(encoding="utf-8")]
        self.assertEqual(offenders, [])

    def test_the_listening_indicator_stops_moving_when_motion_is_reduced(self):
        source = (APP / "MotionSupport.swift").read_text(encoding="utf-8")
        self.assertRegex(source, r"let animated = !reduceMotion &&")
        self.assertRegex(source, r"\.symbolEffect\([^\n]*isActive: animated\)")
        self.assertRegex(source, r"\.animation\(reduceMotion \? nil :")


if __name__ == "__main__":
    unittest.main()

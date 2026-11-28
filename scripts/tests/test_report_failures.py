import importlib.util
import io
from pathlib import Path
import sys
import unittest


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("report_failures", ROOT / "scripts" / "report_failures.py")
report_failures = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(report_failures)


def child(script):
    return [sys.executable, "-c", script]


class FailureLogTests(unittest.TestCase):
    def test_compiler_and_test_errors_point_at_repository_files_once(self):
        log = report_failures.FailureLog("/Users/runner/work/mural/mural")
        compiler = "/Users/runner/work/mural/mural/apps/ios/Core/Chunker.swift:12:9: error: cannot find 'limit' in scope\n"
        log.add(compiler)
        log.add(compiler)
        log.add("/Users/runner/work/mural/mural/apps/ios/Tests/ChunkerTests.swift:40: error: -[CoreTests.ChunkerTests testSplit] : XCTAssertEqual failed\n")
        log.add("/Users/runner/work/mural/mural/apps/ios/Core/Chunker.swift:3:1: warning: unused\n")

        commands = log.annotations("Swift Core tests")

        self.assertEqual(commands[0], "::error file=apps/ios/Core/Chunker.swift,line=12,col=9,title=Swift Core tests::cannot find 'limit' in scope")
        self.assertEqual(commands[1], "::error file=apps/ios/Tests/ChunkerTests.swift,line=40,title=Swift Core tests::-[CoreTests.ChunkerTests testSplit] : XCTAssertEqual failed")
        self.assertEqual(len(commands), 3)
        self.assertTrue(commands[2].startswith("::error title=Swift Core tests (last output)::"))

    def test_unlocated_errors_and_the_final_output_survive_as_single_annotations(self):
        log = report_failures.FailureLog()
        log.add("\x1b[31merror: fatalError\x1b[0m\n")
        log.add("Test Case '-[MuralTests.HistoryTests testSave]' failed (0.2 seconds).\n")
        log.add("** TEST FAILED **\n")
        for index in range(report_failures.TAIL_LINES + 5):
            log.add(f"line {index}: 100% done\r\n")

        grouped, tail = log.annotations("Native tests")

        self.assertEqual(grouped, "::error title=Native tests::error: fatalError%0ATest Case '-[MuralTests.HistoryTests testSave]' failed (0.2 seconds).%0A** TEST FAILED **")
        lines = tail.split("::", 2)[2].split("%0A")
        self.assertEqual(len(lines), report_failures.TAIL_LINES)
        self.assertEqual(lines[0], "line 5: 100%25 done")
        self.assertNotIn("\n", tail)

    def test_annotation_count_stays_within_the_step_limit(self):
        log = report_failures.FailureLog()
        for index in range(40):
            log.add(f"Sources/File{index}.swift:{index + 1}:1: error: failure {index}\n")
            log.add(f"error: loose failure {index}\n")

        commands = log.annotations("Build")

        self.assertLessEqual(len(commands), 10)
        located = [command for command in commands if command.startswith("::error file=")]
        self.assertEqual(len(located), report_failures.LOCATED_LIMIT)
        self.assertIn("33 more located errors are only in the job log.", commands[len(located)])
        self.assertEqual(commands[len(located)].count("loose failure"), report_failures.UNLOCATED_LIMIT)


class RunTests(unittest.TestCase):
    def test_failing_command_keeps_its_output_and_status_then_adds_annotations(self):
        output = io.BytesIO()
        script = "import sys; print('Sources/A.swift:3:5: error: missing return'); print('note'); sys.exit(3)"

        status = report_failures.run(child(script), "Build", "", output)

        text = output.getvalue().decode("utf-8").replace("\r\n", "\n")
        self.assertEqual(status, 3)
        self.assertTrue(text.startswith("Sources/A.swift:3:5: error: missing return\nnote\n"))
        self.assertIn("::error file=Sources/A.swift,line=3,col=5,title=Build::missing return\n", text)

    def test_passing_command_adds_nothing_even_when_it_prints_error_text(self):
        output = io.BytesIO()

        status = report_failures.run(child("print('error: expected in a passing test log')"), "Build", "", output)

        self.assertEqual(status, 0)
        self.assertNotIn(b"::error", output.getvalue())

    def test_command_that_cannot_start_is_reported(self):
        output = io.BytesIO()

        status = report_failures.run(["mural-command-that-does-not-exist"], "Build", "", output)

        self.assertEqual(status, 127)
        self.assertTrue(output.getvalue().startswith(b"::error title=Build::"))


if __name__ == "__main__":
    unittest.main()

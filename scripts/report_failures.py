#!/usr/bin/env python3
"""Run a command and repeat its errors as GitHub annotations when it fails.

Job logs are only readable by signed-in accounts with access to the run.
Annotations are shown on the run summary, so a failed build or test names
its own cause there. The command's output and exit status pass through.
"""
import argparse
import collections
import os
import re
import subprocess
import sys


LOCATED = re.compile(r"^(?P<file>[^:\s][^:]*):(?P<line>\d+):(?:(?P<column>\d+):)? error: (?P<message>.+)$")
UNLOCATED = re.compile(r"\berror: |^Test Case .+ failed|^\*\* .+ FAILED \*\*|^Fatal error")
ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
LOCATED_LIMIT = 7
UNLOCATED_LIMIT = 20
TAIL_LINES = 30


def escape_data(text):
    return text.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")


def escape_property(text):
    return escape_data(text).replace(":", "%3A").replace(",", "%2C")


def relative_path(path, workspace):
    root = workspace.rstrip("/") + "/" if workspace else ""
    return path[len(root):] if root and path.startswith(root) else path


class FailureLog:
    def __init__(self, workspace=""):
        self.workspace = workspace
        self.located = collections.OrderedDict()
        self.unlocated = collections.OrderedDict()
        self.tail = collections.deque(maxlen=TAIL_LINES)

    def add(self, raw_line):
        line = ANSI.sub("", raw_line).rstrip("\r\n")
        if not line.strip():
            return
        self.tail.append(line)
        match = LOCATED.match(line)
        if match:
            key = (relative_path(match["file"], self.workspace), match["line"], match["message"])
            self.located.setdefault(key, match["column"])
        elif UNLOCATED.search(line):
            self.unlocated.setdefault(line.strip())

    def annotations(self, label):
        title = escape_property(label)
        commands = []
        for (path, line, message), column in list(self.located.items())[:LOCATED_LIMIT]:
            position = f"file={escape_property(path)},line={line}" + (f",col={column}" if column else "")
            commands.append(f"::error {position},title={title}::{escape_data(message)}")
        hidden = len(self.located) - LOCATED_LIMIT
        other = list(self.unlocated)[:UNLOCATED_LIMIT]
        if hidden > 0:
            other.insert(0, f"{hidden} more located errors are only in the job log.")
        if other:
            commands.append(f"::error title={title}::{escape_data(chr(10).join(other))}")
        if self.tail:
            tail = "\n".join(self.tail)
            commands.append(f"::error title={escape_property(label + ' (last output)')}::{escape_data(tail)}")
        return commands


def run(command, label, workspace, output):
    log = FailureLog(workspace)
    try:
        process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    except OSError as error:
        output.write(f"::error title={escape_property(label)}::{escape_data(str(error))}\n".encode())
        output.flush()
        return 127
    for raw in process.stdout:
        output.write(raw)
        output.flush()
        log.add(raw.decode("utf-8", "replace"))
    status = process.wait()
    if status == 0:
        return 0
    for command_line in log.annotations(label):
        output.write((command_line + "\n").encode("utf-8"))
    output.flush()
    return status if status > 0 else 1


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--label", required=True)
    parser.add_argument("command", nargs=argparse.REMAINDER)
    arguments = parser.parse_args(argv)
    command = arguments.command[1:] if arguments.command[:1] == ["--"] else arguments.command
    if not command:
        parser.error("a command is required after --")
    return run(command, arguments.label, os.environ.get("GITHUB_WORKSPACE", ""), sys.stdout.buffer)


if __name__ == "__main__":
    sys.exit(main())

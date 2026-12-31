#!/usr/bin/env python3
import sys
import re

RESULTS = {"Ok": "pass", "FAILED!": "fail", "TIMEOUT!": "fail", "Skip": "skip"}
ENDING = r"(Ok|FAILED!|TIMEOUT!|Skip)(?: \(.*\))?"
# "  7: Simple expression parser    : Ok" for a test and "  5.1: Test event
# parsing    : FAILED!" for part of one. Without the result it is the start of
# a test, or the name of one with parts, which are listed after it.
NUMBERED = re.compile(r"\s*(\d+)(?:[.:](\d+))?: (.*?)\s*:(?: " + ENDING + r")?$")
# Up to v6.9 the result has no number, but comes after what the test wrote:
# "Simple expression parser: Ok" or "Parse event definition strings subtest 1: Ok"
UNNUMBERED = re.compile(r".*: " + ENDING + "$")


def slugify(line):
    non_ascii_pattern = r"[^A-Za-z0-9_-]+"
    line = re.sub(r"/tmp/perf.*$", "", line)
    return re.sub(
        r"_-", "_", re.sub(r"(^_|_$)", "", re.sub(non_ascii_pattern, "_", line))
    )


def parse(lines):
    """Find the name and result of each test.

    The numbers are left out of the names, as they change whenever a test is
    added to perf. A part of a test has the name of the test before its own.
    """
    titles = {}
    seen = {}
    current = None

    def result(name, ending):
        seen[name] = seen.get(name, 0) + 1
        if seen[name] > 1:
            name = f"{name}_dup{seen[name]}"
        return name, RESULTS[ending]

    for line in lines:
        # perf writes over its progress, and may use colour
        line = re.sub(r"\x1b\[[0-9;]*[A-Za-z]|\r", "", line).rstrip()
        match = NUMBERED.match(line)
        if match:
            number, part, title, ending = match.groups()
            if part:
                name = slugify(f"{titles.get(number, '')} {title}")
            else:
                titles[number] = title
                name = slugify(title)
            if ending:
                current = None
                yield result(name, ending)
            else:
                current = name
            continue
        match = UNNUMBERED.match(line)
        if match and current and titles:
            title = line[: match.start(1)].rstrip(": ")
            title = re.sub(r" subtest \d+$", "", title)
            if any(title.endswith(known) for known in titles.values()):
                yield result(current, match.group(1))
                current = None
    if current:
        # perf died or was stopped before this finished
        yield result(current, "FAILED!")


if __name__ == "__main__":
    for test, outcome in parse(sys.stdin):
        print(f"{test} {outcome}")

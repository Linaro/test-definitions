#!/usr/bin/env python3
"""Print the numbers of the tests whose names are given, one per line, from
the output of "perf test list" on standard input."""

import re
import sys

wanted = {name.strip() for name in sys.argv[1].splitlines() if name.strip()}
numbers = {}
for line in sys.stdin:
    match = re.match(r"\s*(\d+): (.*\S)", line)
    if match:
        numbers.setdefault(match.group(2), []).append(match.group(1))

missing = sorted(wanted - set(numbers))
if missing:
    print("perf has no test called: " + ", ".join(missing), file=sys.stderr)
    sys.exit(1)
print(",".join(number for name in sorted(wanted) for number in numbers[name]))

#!/usr/bin/env python3
"""Look up the tests whose names are given, one per line, in the output of
"perf test list" on standard input. Print their numbers on one line, and then
any names that perf doesn't have, one per line."""

import re
import sys

wanted = {name.strip() for name in sys.argv[1].splitlines() if name.strip()}
numbers = {}
for line in sys.stdin:
    match = re.match(r"\s*(\d+): (.*\S)", line)
    if match:
        numbers.setdefault(match.group(2), []).append(match.group(1))

print(",".join(n for name in sorted(wanted) for n in numbers.get(name, [])))
for name in sorted(wanted - set(numbers)):
    print(name)

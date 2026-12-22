#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Print the UI tests that failed in a result bundle, as xcodebuild arguments.

    tools/failed-tours.py ui-tours.xcresult

Prints nothing when none failed, or when more than MOST did: a few failures
can be a simulator that stopped answering, many are a broken app.
"""

import json
import subprocess
import sys

MOST = 3


def failed(node, bundle=None):
    kind = node.get("nodeType", "")
    if kind == "UI test bundle":
        bundle = node["name"]
    if kind == "Test Case":
        if node.get("result") == "Failed":
            yield f"{bundle}/{node['nodeIdentifier'].removesuffix('()')}"
        return
    for child in node.get("children", []):
        yield from failed(child, bundle)


def main() -> int:
    run = subprocess.run(
        ["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", sys.argv[1]],
        capture_output=True, text=True)
    if run.returncode != 0:
        print(run.stderr.strip(), file=sys.stderr)
        return 0
    tests = sorted({t for node in json.loads(run.stdout)["testNodes"] for t in failed(node)})
    if len(tests) <= MOST:
        for test in tests:
            print(f"-only-testing:{test}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

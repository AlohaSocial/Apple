#!/usr/bin/env python3
"""Every user-facing string needs a translator comment, and a package string
needs its package's bundle.

A bare `Text("...")` is a string a translator cannot place. `Text(verbatim:)`
is the escape hatch for things that are not language — a separator, a handle,
a number already formatted. The comment may sit on a following line, so this
reads the call rather than the line (docs/12 §4).

A package's catalog ships as its own resource bundle inside the app, and a
lookup that names no bundle searches the app's main bundle, which has none of
the package's strings, so their translations are never shown. In package
sources, every `Text("...")`, `String(localized:)`,
`AttributedString(localized:)` and `LocalizedStringResource("...")` therefore
passes `bundle: .module`, and so does a `Text` that picks between two
literals. SwiftUI calls that take a bare literal as their title
(`Button("...")`, `Tab("...")`, `.alert("...")`) are not used: they cannot name
a bundle.
App Intents metadata is the exception. The system reads it from the app, so
`LocalizedStringResource` in a file that imports AppIntents is left alone.
"""
import pathlib
import re
import sys

PACKAGE_ROOTS = [
    "Packages/AlohaModels/Sources", "Packages/AlohaNetwork/Sources",
    "Packages/AlohaStore/Sources", "Packages/AlohaMedia/Sources",
    "Packages/AlohaIntelligence/Sources", "Packages/AlohaDesign/Sources",
    "Packages/AlohaUI/Sources",
]
ROOTS = PACKAGE_ROOTS + [
    "AlohaSocial", "AlohaSocialWatch", "AlohaSocialTV", "AlohaWidgets", "AlohaShareExtension",
    "AlohaSocialMac",
]

CALL = re.compile(r'\bText\(\s*"')
LOCALIZED = re.compile(
    r'(?<![\w.])(?:Text\(\s*"|(?:Attributed)?String\(\s*localized:|'
    r'LocalizedStringResource\(\s*")')
# `Text(isOn ? "On" : "Off")` is as much a pair of keys as `Text("On")` is one,
# and `Label` the same.
CHOSEN = re.compile(
    r'(?<![\w.])(?:Text|Label|Button|Toggle)\(\s*(?!verbatim:)[\w.!()]+[^"(){},:]*(?<!\?)\?\s*"')
# A title given as a bare literal is a LocalizedStringKey, which is always
# looked up in the main bundle. An empty title (a hidden picker label) is not
# language.
BARE_TITLE = re.compile(
    r'(?<![\w.])(?:Button|Tab|Label|Toggle|Section|Picker|Menu|TextField|'
    r'LabeledContent|ProgressView)\(\s*"(?!")'
    r'|\.(?:alert|confirmationDialog|navigationTitle|help|accessibilityLabel|'
    r'accessibilityHint|value)\(\s*"(?!")')


def call_text(source, start):
    """The call that opens at or after `start`, up to its closing parenthesis.
    Parentheses inside strings do not count; those of an interpolation do."""
    index = source.index("(", start)
    depth = 0
    in_string = False
    interpolations = []  # the depth at which each open interpolation began
    while index < len(source):
        char = source[index]
        if in_string:
            if source.startswith("\\(", index):
                interpolations.append(depth)
                depth += 1
                in_string = False
                index += 2
                continue
            if char == "\\":
                index += 2
                continue
            if char == '"':
                in_string = False
        elif char == '"':
            in_string = True
        elif char == "(":
            depth += 1
        elif char == ")":
            depth -= 1
            if interpolations and depth == interpolations[-1]:
                interpolations.pop()
                in_string = True
            elif depth == 0:
                return source[start:index + 1]
        index += 1
    return source[start:]


offenders = []
unbundled = []

for root in ROOTS:
    base = pathlib.Path(root)
    if not base.exists():
        continue
    in_package = root in PACKAGE_ROOTS
    for file in base.rglob("*.swift"):
        source = file.read_text()
        lines = source.splitlines()
        for index, line in enumerate(lines):
            if line.lstrip().startswith("//"):
                continue
            if not CALL.search(line):
                continue
            # The call may wrap; look ahead until its closing paren.
            window = "\n".join(lines[index:index + 4])
            if "comment:" in window or "verbatim:" in window:
                continue
            offenders.append(f"{file}:{index + 1}: {line.strip()}")

        if not in_package:
            continue
        intents = re.search(r"^import AppIntents\b", source, re.M) is not None
        for pattern in (LOCALIZED, BARE_TITLE, CHOSEN):
            for match in pattern.finditer(source):
                number = source.count("\n", 0, match.start()) + 1
                line = lines[number - 1]
                if line.lstrip().startswith("//"):
                    continue
                if pattern is LOCALIZED:
                    if intents and match.group().startswith("LocalizedStringResource"):
                        continue
                    call = call_text(source, match.start())
                    # `String(localized: resource)` takes a
                    # LocalizedStringResource, which carries its own bundle.
                    if re.fullmatch(r"String\(\s*localized:\s*[\w.]+\s*\)", call):
                        continue
                    if re.search(r"\bbundle:", call):
                        continue
                if pattern is CHOSEN and re.search(
                        r"\bbundle:", call_text(source, match.start())):
                    continue
                unbundled.append(f"{file}:{number}: {line.strip()}")

failed = False
if offenders:
    print("Strings without a translator comment:")
    print("\n".join(offenders))
    failed = True
if unbundled:
    print("Package strings that do not name the package's bundle (bundle: .module):")
    print("\n".join(unbundled))
    failed = True
if failed:
    sys.exit(1)

print("localisation gate: clean")

#!/usr/bin/env python3
"""Reject App checks missing from either supported regression entry point."""

import pathlib
import re
import sys

root = pathlib.Path(__file__).resolve().parents[1] / "SvnDockAppTests"
smoke = (root / "SmokeMain.swift").read_text()
failures = []
for path in sorted(root.glob("*Checks.swift")):
    name = path.stem
    source = path.read_text()
    methods = set(re.findall(r"^    static func (\w+)\(\)(?![^\n{]*->)", source, re.M))
    if re.search(r"^    static func run\(\)", source, re.M):
        methods.add("run")
    run = re.search(r"static func run\(\)[^{]*\{([^}]+)\}", source)
    run_calls = set(re.findall(r"\b(\w+)\(\)", run[1])) if run else set()
    wrapper = root / (name.removesuffix("Checks") + "Tests.swift")
    for label, text in (("XCTest", wrapper.read_text() if wrapper.exists() else ""), ("smoke", smoke)):
        calls = set(re.findall(re.escape(name) + r"\.(\w+)\(", text))
        covered = calls | (run_calls if "run" in calls else set())
        missing = (methods - {"run"}) - covered
        if not methods or (methods == {"run"} and "run" not in calls):
            missing.add("run")
        failures.extend(f"{label}: {name}.{method} is not registered" for method in sorted(missing))
if failures:
    sys.exit("\n".join(failures))
print("App regression registration matches XCTest and smoke entry points")

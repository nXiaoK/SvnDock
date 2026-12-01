#!/usr/bin/env python3
"""Check Swift source rules and require the production app identity."""
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys

# Preserve line numbers while removing comments and string literal contents.
NON_CODE = re.compile(r'//[^\n]*|/\*.*?\*/|""".*?"""|"(?:\\.|[^"\\])*"', re.DOTALL)
FORBIDDEN = re.compile(
    r"\bnonisolated\s*\(\s*unsafe\s*\)|\bwithExtendedLifetime\b|"
    r"\bDispatchQueue\s*\.\s*main\s*\.\s*asyncAfter\b|\btry\s*!|\bfatalError\s*\("
)
TOKENS = re.compile(r"\b(?:for|while|repeat)\b|\bTask\s*\.\s*sleep\b|[{}]")
PRODUCTION_SCHEME = "svndock"
PRODUCTION_APP_ID = "com.svndock.app"
PREVIEW_IDENTITY = re.compile(
    rf"(?<![\w.-])(?:{re.escape(PRODUCTION_APP_ID)}\.preview|{PRODUCTION_SCHEME}-preview)(?![\w-])",
    re.IGNORECASE,
)


def production_configuration(root):
    config = dict(re.findall(r"^(SVNDOCK_[A-Z_]+)[ \t]*=[ \t]*(.+)$",
                             (root / "Config/Identity.xcconfig").read_text(), re.MULTILINE))
    expected = {"SVNDOCK_APP_IDENTIFIER": PRODUCTION_APP_ID, "SVNDOCK_URL_SCHEME": PRODUCTION_SCHEME,
                "SVNDOCK_IDENTITY_PHASE": "production", "SVNDOCK_DISPLAY_NAME": "SvnDock"}
    if config != expected:
        raise SystemExit("Config/Identity.xcconfig must declare the production app identity.")
    return config


def valid_source_plist(path):
    with path.open("rb") as file:
        info = plistlib.load(file)
    if path.suffix == ".entitlements":
        return True
    return all(scheme in ("$(SVNDOCK_URL_SCHEME)", PRODUCTION_SCHEME)
               for url_type in info.get("CFBundleURLTypes", []) for scheme in url_type.get("CFBundleURLSchemes", []))


def violations(source):
    code = NON_CODE.sub(lambda match: re.sub(r"[^\n]", " ", match[0]), source)
    for match in FORBIDDEN.finditer(code):
        if match[0].startswith("fatalError"):
            prefix = code[:match.start()]
            if re.search(r"\brequired\s+init\?\s*\(\s*coder\s*:[^{}]+\)\s*\{[^{}]*$", prefix):
                continue
        yield match.start(), match[0]

    loop_stack = []
    pending_loop = False
    for match in TOKENS.finditer(code):
        token = match[0]
        if token in ("for", "while", "repeat"):
            pending_loop = True
        elif token == "{":
            loop_stack.append(pending_loop)
            pending_loop = False
        elif token == "}":
            if loop_stack:
                loop_stack.pop()
            pending_loop = False
        elif any(loop_stack):
            yield match.start(), "Task.sleep inside a loop"


def main():
    production_configuration(Path.cwd())
    failed = False
    for directory in ("Sources", "App"):
        for path in sorted(Path(directory).rglob("*.swift")):
            source = path.read_text(encoding="utf-8")
            for offset, pattern in violations(source):
                print(f"{path}:{source.count(chr(10), 0, offset) + 1}: {pattern}", file=sys.stderr)
                failed = True
    names = subprocess.check_output(["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"])
    for name in sorted(set(names.split(b"\0")) - {b""}):
        path = Path(os.fsdecode(name))
        if path.parts[0] in ("Docs", "Legacy") or path.suffix == ".md" or path.is_symlink() or not path.is_file():
            continue
        if path.suffix in (".plist", ".entitlements") and not valid_source_plist(path):
            print(f"{path}: unexpected URL scheme in source plist", file=sys.stderr)
            failed = True
        source = path.read_bytes().decode("utf-8", errors="replace")
        for match in PREVIEW_IDENTITY.finditer(source):
            print(f"{path}:{source.count(chr(10), 0, match.start()) + 1}: preview identity in production source",
                  file=sys.stderr)
            failed = True
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())

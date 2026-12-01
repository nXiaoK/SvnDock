#!/usr/bin/env python3
"""Check Swift source rules and prevent use of the installed app's identity."""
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
OFFICIAL_SCHEME = "svn" + "dock"
OFFICIAL_APP_ID = ".".join(("com", OFFICIAL_SCHEME, "app"))
PREVIEW_APP_ID = OFFICIAL_APP_ID + ".preview"
PREVIEW_SCHEME = OFFICIAL_SCHEME + "-preview"
OFFICIAL_IDENTITY = re.compile(
    rf"(?i:(?<![\w.-]){re.escape(OFFICIAL_APP_ID)}(?!\.preview\b|[\w-]))|"
    rf"(?<![\w.-])(?i:{OFFICIAL_SCHEME}):(?:\\?/)|"
    rf"""["']{OFFICIAL_SCHEME}["']|>\s*{OFFICIAL_SCHEME}\s*<|(?:[:=]|^\s*-)\s*{OFFICIAL_SCHEME}\s*\r?$""",
    re.MULTILINE,
)


def preview_configuration(root):
    config = dict(re.findall(r"^(SVNDOCK_[A-Z_]+)\s*=\s*(.+)$",
                             (root / "Config/Identity.xcconfig").read_text(), re.MULTILINE))
    expected = {"SVNDOCK_APP_IDENTIFIER": PREVIEW_APP_ID, "SVNDOCK_URL_SCHEME": PREVIEW_SCHEME,
                "SVNDOCK_IDENTITY_PHASE": "preview", "SVNDOCK_DISPLAY_NAME": "SvnDock Preview"}
    if config != expected:
        raise SystemExit("Config/Identity.xcconfig must declare the preview app identity.")
    return config


def valid_source_plist(path):
    with path.open("rb") as file:
        info = plistlib.load(file)
    if path.suffix == ".entitlements":
        return True
    return all(scheme in ("$(SVNDOCK_URL_SCHEME)", PREVIEW_SCHEME)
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
    preview_configuration(Path.cwd())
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
        if path.parts[0] in ("Docs", "Legacy") or path.is_symlink() or not path.is_file():
            continue
        if path.suffix in (".plist", ".entitlements") and not valid_source_plist(path):
            print(f"{path}: non-preview URL scheme in source plist", file=sys.stderr)
            failed = True
        source = path.read_bytes().decode("utf-8", errors="replace")
        for match in OFFICIAL_IDENTITY.finditer(source):
            print(f"{path}:{source.count(chr(10), 0, match.start()) + 1}: production identity in preview source",
                  file=sys.stderr)
            failed = True
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())

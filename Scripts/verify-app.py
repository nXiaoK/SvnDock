#!/usr/bin/env python3
"""Verify the signed production app and the one embedded Finder Sync extension."""
import argparse
from pathlib import Path
import plistlib
import re
import runpy
import subprocess


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def run(*args):
    return subprocess.run(args, check=True, capture_output=True)


def verify_component(bundle, identifier, revision, arch, entitlements):
    with (bundle / "Contents/Info.plist").open("rb") as file:
        info = plistlib.load(file)
    require(info.get("CFBundleIdentifier") == identifier, f"{bundle.name} has the wrong bundle identifier.")
    require(info.get("SvnDockSourceRevision") == revision, f"{bundle.name} embeds the wrong revision.")
    executable = bundle / "Contents/MacOS" / info["CFBundleExecutable"]
    require(run("/usr/bin/lipo", "-archs", executable).stdout.decode().strip() == arch,
            f"{bundle.name} has the wrong architecture.")
    signature = run("/usr/bin/codesign", "-dvv", bundle).stderr.decode()
    require("Signature=adhoc" in signature.splitlines() and f"Identifier={identifier}" in signature.splitlines()
            and re.search(r"^CodeDirectory .*flags=[^\n]*\bruntime\b", signature, re.MULTILINE),
            f"{bundle.name} lacks the expected ad-hoc hardened signature.")
    signed = run("/usr/bin/codesign", "-d", "--xml", "--entitlements", "-", bundle).stdout
    require((plistlib.loads(signed) if signed.strip() else {}) == entitlements,
            f"{bundle.name} has unexpected signed entitlements.")
    return info


def contains_preview_identity(value, search):
    if isinstance(value, str):
        return search(value) is not None
    if isinstance(value, dict):
        return any(contains_preview_identity(item, search) for item in (*value.keys(), *value.values()))
    if isinstance(value, list):
        return any(contains_preview_identity(item, search) for item in value)
    return False


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("revision")
    parser.add_argument("arch")
    args = parser.parse_args()
    scripts = Path(__file__).resolve().parent
    guard = runpy.run_path(str(scripts / "check-source.py"))
    config = guard["production_configuration"](scripts.parent)
    identifier = config["SVNDOCK_APP_IDENTIFIER"]
    scheme = config["SVNDOCK_URL_SCHEME"]
    phase = config["SVNDOCK_IDENTITY_PHASE"]
    subprocess.run(("/usr/bin/codesign", "--verify", "--deep", "--strict", args.app), check=True)
    app = verify_component(args.app, identifier, args.revision, args.arch, {})
    resources = args.app / "Contents/Resources"
    require(app.get("CFBundleIconName") == "AppIcon" and app.get("CFBundleIconFile") == "AppIcon"
            and (resources / "Assets.car").is_file() and (resources / "AppIcon.icns").is_file(),
            "The production app must bundle and reference the AppIcon resources.")
    require(app.get("CFBundleURLTypes") == [{
        "CFBundleTypeRole": "Viewer",
        "CFBundleURLName": identifier,
        "CFBundleURLSchemes": [scheme],
    }], "The app must register only the production URL scheme.")

    plugins = args.app / "Contents/PlugIns"
    extension = plugins / "SvnDockFinder.appex"
    require(plugins.is_dir() and set(plugins.iterdir()) == {extension}, "Expected exactly one embedded Finder extension.")
    finder = verify_component(extension, identifier + ".finder", args.revision, args.arch, {
        "com.apple.security.app-sandbox": True,
        "com.apple.security.temporary-exception.files.home-relative-path.read-write": [
            "/Library/Application Support/SvnDock/Shared/"
        ],
    })
    require(finder.get("CFBundlePackageType") == "XPC!", "Incorrect Finder extension bundle type.")
    require(finder.get("NSExtension") == {
        "NSExtensionPointIdentifier": "com.apple.FinderSync",
        "NSExtensionPrincipalClass": "SvnDockFinder.FinderSync",
    }, "Incorrect Finder Sync entry point.")
    require("CFBundleURLTypes" not in finder, "The Finder extension must not register a URL scheme.")
    for key in ("CFBundleVersion", "CFBundleShortVersionString", "LSMinimumSystemVersion"):
        require(app.get(key) == finder.get(key), f"Finder extension and app disagree on {key}.")
    for bundle in (app, finder):
        require(bundle.get("CFBundleDisplayName") == config["SVNDOCK_DISPLAY_NAME"], "Incorrect production display name.")
        require(bundle.get("SvnDockAppIdentifier") == identifier and bundle.get("SvnDockURLScheme") == scheme
                and bundle.get("SvnDockIdentityPhase") == phase, "Bundle routing metadata differs from the production configuration.")
        require(not contains_preview_identity(bundle, guard["PREVIEW_IDENTITY"].search),
                "A built Info.plist references the preview identity.")
    print(f"Verified ad-hoc production app and Finder extension ({args.arch}, {scheme}).")


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        raise SystemExit(error.stderr.decode() if error.stderr else str(error)) from error

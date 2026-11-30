#!/usr/bin/env python3
"""Check that opt-in package retention never removes unrecognized outputs."""

import json
import os
import pathlib
import subprocess
import tempfile

script = pathlib.Path(__file__).resolve().with_name("package-dist.sh")
with tempfile.TemporaryDirectory(prefix="svndock-package-retention-") as temporary:
    root = pathlib.Path(temporary)
    recognized = []
    for index in range(3):
        revision = str(index) * 40
        folder = root / f"SvnDock-0.4.1-{revision[:12]}-arm64"
        folder.mkdir()
        (folder / "package.json").write_text(json.dumps({
            "formatVersion": 1, "version": "0.4.1", "revision": revision,
            "architecture": "arm64", "archive": folder.name + ".zip",
        }))
        os.utime(folder, (index + 1, index + 1))
        recognized.append(folder)
    unknown = root / "SvnDock-existing-manual-package"
    unknown.mkdir()
    (unknown / "keep.txt").write_text("preserve")
    symlink = root / "SvnDock-0.4.1-deadbeef0000-arm64"
    symlink.symlink_to(unknown, target_is_directory=True)
    malformed = root / "SvnDock-0.4.1-badbadbadbad-arm64"
    malformed.mkdir()
    (malformed / "package.json").write_text('{"formatVersion": 1, "version": []}')
    subprocess.run([str(script), "--prune-only", "--keep", "2", "--output-root", str(root)], check=True)
    assert not recognized[0].exists() and all(path.exists() for path in recognized[1:])
    assert (unknown / "keep.txt").read_text() == "preserve"
    assert symlink.is_symlink() and malformed.exists()
    assert not (root / ".package-dist.lock").exists()
    for count in ("0", "-1", "two"):
        result = subprocess.run([str(script), "--prune-only", "--keep", count,
                                 "--output-root", str(root)], capture_output=True)
        assert result.returncode == 2
    assert all(path.exists() for path in recognized[1:])
print("Package retention preserves unrecognized outputs and rejects invalid counts")

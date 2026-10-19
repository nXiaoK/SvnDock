#!/usr/bin/env python3
"""Run opt-in Core smoke paths against disposable local SVN repositories."""

import os
import pathlib
import shutil
import subprocess
import sys
import tempfile

root = pathlib.Path(__file__).resolve().parents[1]
svn = shutil.which("svn")
svnadmin = shutil.which("svnadmin")
if not svn or not svnadmin:
    sys.exit("SVN 1.14 and svnadmin are required for integration checks")


def run(*arguments):
    subprocess.run([svn, *map(str, arguments)], check=True, stdout=subprocess.DEVNULL)


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)


with tempfile.TemporaryDirectory(prefix="svndock-core-integration-") as temporary:
    fixtures = pathlib.Path(temporary)

    def checkout(name):
        repository = fixtures / (name + "-repository")
        subprocess.run([svnadmin, "create", str(repository)], check=True)
        working_copy = fixtures / name
        run("checkout", repository.as_uri(), working_copy)
        return repository, working_copy

    _, integration = checkout("general")

    resolve_repository, resolve = checkout("resolve")
    write(resolve / "conflict.txt", "base\n")
    run("add", resolve / "conflict.txt")
    run("commit", resolve, "-m", "Create conflict fixture")
    peer = fixtures / "resolve-peer"
    run("checkout", resolve_repository.as_uri(), peer)
    write(peer / "conflict.txt", "repository version\n")
    run("commit", peer, "-m", "Change repository side")
    write(resolve / "conflict.txt", "working version\n")
    run("update", "--accept", "postpone", resolve)

    _, history = checkout("history")
    trunk = history / "trunk"
    for path, text in {
        "keep.txt": "before\n", "gone.txt": "removed content\n",
        "source/child.txt": "original child\n", "move.txt": "original move\n",
        "replaced.txt": "original replacement\n",
    }.items():
        write(trunk / path, text)
    (trunk / "binary.bin").write_bytes(b"\0original binary\n")
    run("add", trunk)
    run("propset", "svn:mime-type", "application/octet-stream", trunk / "binary.bin")
    run("commit", history, "-m", "Create history fixture")
    run("update", history)
    write(trunk / "keep.txt", "after\n")
    run("delete", trunk / "gone.txt")
    write(trunk / "新增 @ 文件.txt", "新文件\n")
    run("add", str(trunk / "新增 @ 文件.txt") + "@")
    # SVN's short-file heuristic can classify all-Chinese UTF-8 text as binary.
    run("propset", "svn:mime-type", "text/plain", str(trunk / "新增 @ 文件.txt") + "@")
    run("copy", trunk / "source", trunk / "copied")
    write(trunk / "copied/child.txt", "edited copy\n")
    run("move", trunk / "move.txt", trunk / "moved.txt")
    write(trunk / "moved.txt", "moved edit\n")
    run("delete", trunk / "replaced.txt")
    write(trunk / "replaced.txt", "new replacement\n")
    run("add", trunk / "replaced.txt")
    (trunk / "binary.bin").write_bytes(b"\0changed binary\n")
    run("propset", "svn:ignore", "*.ignored", trunk)
    run("commit", history, "-m", "Exercise revision change kinds")
    run("delete", trunk / "keep.txt")
    run("commit", history, "-m", "Delete historical target at HEAD")

    environment = dict(os.environ, SVNDOCK_INTEGRATION_WC=str(integration),
                       SVNDOCK_RESOLVE_WC=str(resolve), SVNDOCK_HISTORY_WC=str(history),
                       SVNDOCK_MISSING_DELETE_INTEGRATION="1", SVNDOCK_TARGETS_INTEGRATION="1")
    command = sys.argv[1:] or ["swift", "run", "--disable-sandbox", "-c", "release",
                              "-Xswiftc", "-warnings-as-errors", "SvnDockCoreSmoke"]
    result = subprocess.run(command, cwd=root, env=environment)
    sys.exit(result.returncode)

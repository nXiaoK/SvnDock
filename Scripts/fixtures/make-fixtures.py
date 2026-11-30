#!/usr/bin/env python3
"""Create disposable Subversion fixtures for SvnDock tests and manual checks.

Every scenario lives in its own directory below --out and never touches the
user's Subversion configuration: all commands run with a private --config-dir.
Each scenario writes expected.json describing what a correct client must show.

    Scripts/fixtures/make-fixtures.py --out /tmp/svndock-fixtures --scenario all
"""
import argparse, json, os, random, shutil, subprocess, sys, unicodedata

SVN = os.environ.get("SVNDOCK_SVN_PATH") or shutil.which("svn") or "/opt/homebrew/bin/svn"
SVNADMIN = shutil.which("svnadmin") or os.path.join(os.path.dirname(SVN), "svnadmin")


class Sandbox:
    def __init__(self, root):
        self.root = os.path.realpath(root)
        if os.path.exists(self.root):
            shutil.rmtree(self.root)
        os.makedirs(self.root)
        self.config = os.path.join(self.root, "svn-config")
        self.repo = os.path.join(self.root, "repo")
        subprocess.run([SVNADMIN, "create", self.repo], check=True)
        self.url = "file://" + self.repo

    def svn(self, *args, cwd=None, check=True):
        cmd = [SVN, "--non-interactive", "--config-dir", self.config, "--username", "fixture",
               "--config-option", "config:auth:password-stores=", "--no-auth-cache", *args]
        return subprocess.run(cmd, cwd=cwd, check=check, capture_output=True, text=True)

    def checkout(self, name, subpath=""):
        path = os.path.join(self.root, name)
        self.svn("checkout", "-q", self.url + subpath, path)
        return path

    def commit(self, wc, message):
        self.svn("commit", "-q", "-m", message, cwd=wc)
        self.svn("update", "-q", cwd=wc)

    def write_expected(self, data):
        with open(os.path.join(self.root, "expected.json"), "w") as handle:
            json.dump(data, handle, ensure_ascii=False, indent=2, sort_keys=True)


def write(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as handle:
        handle.write(data if isinstance(data, bytes) else data.encode("utf-8"))


def java_source(package, name, methods, eol="\r\n"):
    lines = ["package %s;" % package, "", "import java.util.List;", "import java.util.Map;", "", "public class %s {" % name, ""]
    for index in range(methods):
        lines += ["    public String method%d(String input, Map<String, Object> params) {" % index,
                  "        // 处理业务逻辑 %d" % index, '        return input + "-%d";' % index, "    }", ""]
    lines.append("}")
    return (eol.join(lines) + eol).encode("utf-8")


def eol_noise(out, files=2280, flipped=1974, real=4):
    """A CRLF repository whose working files were rewritten with LF (for example by
    Git with core.autocrlf=input). Only a handful of files carry content changes."""
    box = Sandbox(out)
    wc = box.checkout("wc")
    rng = random.Random(1)
    paths = []
    per_package = 57
    for index in range(files):
        module, package = index // (per_package * 5), (index // per_package) % 5
        rel = "module-%02d/src/main/java/com/example/app/pkg%02d/Service%05d.java" % (module, package, index)
        write(os.path.join(wc, rel), java_source("com.example.app.pkg%02d" % package, "Service%05d" % index, rng.randint(20, 60)))
        paths.append(rel)
    for top in sorted({p.split("/")[0] for p in paths}):
        box.svn("add", "-q", top, cwd=wc)
    box.commit(wc, "initial import (CRLF)")
    for rel in paths[:flipped]:
        full = os.path.join(wc, rel)
        with open(full, "rb") as handle:
            data = handle.read()
        write(full, data.replace(b"\r\n", b"\n"))
    step = max(1, flipped // real)
    real_paths = [paths[i] for i in range(10, flipped, step)][:real]
    for rel in real_paths:
        full = os.path.join(wc, rel)
        with open(full, "rb") as handle:
            data = handle.read()
        write(full, data.replace(b'return input + "-3";', b'return input.trim() + "-3"; // real change'))
    write(os.path.join(wc, "module-00/NewFeature.java"), "public class NewFeature {}\n")
    box.svn("add", "-q", "module-00/NewFeature.java", cwd=wc)
    for index in range(5):
        write(os.path.join(wc, "module-00/notes/todo-%d.txt" % index), "todo\n")
    box.write_expected({
        "workingCopy": "wc", "modified": flipped, "eolOnly": flipped - len(real_paths),
        "contentChanged": sorted(real_paths), "added": ["module-00/NewFeature.java"],
        "unversioned": ["module-00/notes"], "repositoryLineEnding": "CRLF", "workingLineEnding": "LF",
    })


def conflicts(out):
    """Text (with auto-mergeable neighbours), binary, property and tree conflicts."""
    box = Sandbox(out)
    seed = box.checkout("seed")
    write(os.path.join(seed, "src/Invoice.java"), java_source("com.example.billing", "Invoice", 12))
    write(os.path.join(seed, "src/Removed.java"), java_source("com.example.billing", "Removed", 3))
    write(os.path.join(seed, "assets/logo.bin"), bytes(range(256)) * 8)
    write(os.path.join(seed, "config/app.properties"), "name=demo\r\n")
    box.svn("add", "-q", "src", "assets", "config", cwd=seed)
    box.svn("propset", "-q", "owner", "team-a", "config/app.properties", cwd=seed)
    box.commit(seed, "base")
    theirs, mine = box.checkout("theirs"), box.checkout("wc")

    def edit(wc, rel, pairs):
        full = os.path.join(wc, rel)
        with open(full, "rb") as handle:
            data = handle.read()
        for old, new in pairs:
            assert old in data, old
            data = data.replace(old, new)
        write(full, data)

    edit(theirs, "src/Invoice.java", [(b'return input + "-1";', b'return input.toUpperCase() + "-1"; // theirs'),
                                      (b'return input + "-5";', b'return input + "-5-theirs-only";')])
    write(os.path.join(theirs, "assets/logo.bin"), bytes(reversed(range(256))) * 8)
    box.svn("propset", "-q", "owner", "team-b", "config/app.properties", cwd=theirs)
    box.svn("delete", "-q", "src/Removed.java", cwd=theirs)
    box.commit(theirs, "incoming changes")

    edit(mine, "src/Invoice.java", [(b'return input + "-1";', b'return input.trim() + "-1"; // mine'),
                                    (b'return input + "-9";', b'return input + "-9-mine-only";')])
    write(os.path.join(mine, "assets/logo.bin"), bytes([7]) * 2048)
    box.svn("propset", "-q", "owner", "team-c", "config/app.properties", cwd=mine)
    edit(mine, "src/Removed.java", [(b'return input + "-0";', b'return input + "-0-local";')])
    box.svn("update", "--accept", "postpone", cwd=mine, check=False)
    box.write_expected({
        "workingCopy": "wc",
        "textConflicts": ["src/Invoice.java"], "binaryConflicts": ["assets/logo.bin"],
        "propertyConflicts": ["config/app.properties"], "treeConflicts": ["src/Removed.java"],
        "textConflictBlocks": 1, "autoMergedFromTheirs": 1, "autoMergedFromMine": 1,
    })


def missing(out):
    """Versioned items deleted from disk, a missing scheduled addition and an interrupted-looking tree."""
    box = Sandbox(out)
    wc = box.checkout("wc")
    for index in range(40):
        write(os.path.join(wc, "lib/vendor/pkg%02d/module%02d.py" % (index // 8, index)), "x = %d\n" % index)
    write(os.path.join(wc, "README.txt"), "readme\n")
    box.svn("add", "-q", "lib", "README.txt", cwd=wc)
    box.commit(wc, "base")
    shutil.rmtree(os.path.join(wc, "lib/vendor"))
    write(os.path.join(wc, "pending.txt"), "pending\n")
    box.svn("add", "-q", "pending.txt", cwd=wc)
    os.remove(os.path.join(wc, "pending.txt"))
    box.write_expected({"workingCopy": "wc", "missingVersionedRoots": ["lib/vendor"], "missingVersionedItems": 46,
                        "missingAdditions": ["pending.txt"]})


def unicode_and_encodings(out):
    """File names that must reach svn byte-for-byte, and non-UTF-8 text content."""
    box = Sandbox(out)
    wc = box.checkout("wc")
    names = [unicodedata.normalize("NFC", "café.txt"), unicodedata.normalize("NFD", "résumé.txt"), "한글 파일.txt",
             "带空格 的文件.txt", "semi;colon.txt", "at@sign.txt", "中文目录/说明.txt"]
    for name in names:
        write(os.path.join(wc, name), "v1\n")
    write(os.path.join(wc, "legacy/gbk.properties"), "title=订单管理\r\nowner=财务\r\n".encode("gb18030"))
    write(os.path.join(wc, "legacy/bom.txt"), b"\xef\xbb\xbf" + "带 BOM 的文本\n".encode("utf-8"))
    box.svn("add", "-q", "--force", ".", cwd=wc)
    box.commit(wc, "unicode names and legacy encodings")
    for name in names:
        write(os.path.join(wc, name), "v2\n")
    write(os.path.join(wc, "legacy/gbk.properties"), "title=订单中心\r\nowner=财务\r\n".encode("gb18030"))
    box.write_expected({"workingCopy": "wc", "modifiedNames": sorted(names + ["legacy/gbk.properties"]),
                        "gb18030": ["legacy/gbk.properties"], "utf8WithBOM": ["legacy/bom.txt"]})


def incoming(out):
    """A working copy that is behind the repository: incoming changes and an out-of-date commit."""
    box = Sandbox(out)
    wc = box.checkout("wc")
    for index in range(6):
        write(os.path.join(wc, "docs/page%d.md" % index), "# page %d\n\nline\n" % index)
    box.svn("add", "-q", "docs", cwd=wc)
    box.commit(wc, "base")
    other = box.checkout("other")
    write(os.path.join(other, "docs/page0.md"), "# page 0\n\nline changed upstream\n")
    write(os.path.join(other, "docs/page9.md"), "# page 9\n")
    box.svn("add", "-q", "docs/page9.md", cwd=other)
    box.svn("delete", "-q", "docs/page5.md", cwd=other)
    box.commit(other, "upstream edits")
    write(os.path.join(wc, "docs/page0.md"), "# page 0\n\nline changed locally\n")
    write(os.path.join(wc, "docs/page1.md"), "# page 1\n\nlocal only\n")
    box.write_expected({"workingCopy": "wc", "incoming": {"modified": ["docs/page0.md"], "added": ["docs/page9.md"],
                        "deleted": ["docs/page5.md"]}, "outOfDateOnCommit": ["docs/page0.md"], "cleanCommit": ["docs/page1.md"]})


SCENARIOS = {"eol-noise": eol_noise, "conflicts": conflicts, "missing": missing,
             "unicode": unicode_and_encodings, "incoming": incoming}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", required=True, help="directory that receives one sub-directory per scenario")
    parser.add_argument("--scenario", default="all", choices=["all", *SCENARIOS])
    parser.add_argument("--small", action="store_true", help="use a 120-file eol-noise fixture for fast unit tests")
    args = parser.parse_args()
    for name, build in SCENARIOS.items():
        if args.scenario not in ("all", name):
            continue
        target = os.path.join(args.out, name)
        if name == "eol-noise" and args.small:
            build(target, files=120, flipped=100, real=3)
        else:
            build(target)
        print("created", target)


if __name__ == "__main__":
    sys.exit(main())

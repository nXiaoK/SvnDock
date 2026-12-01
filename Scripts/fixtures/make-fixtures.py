#!/usr/bin/env python3
"""Create disposable Subversion fixtures for SvnDock tests and manual checks.

Every scenario lives in its own directory below --out and never touches the
user's Subversion configuration: all commands run with a private --config-dir.
Each scenario writes expected.json describing what a correct client must show.

    Scripts/fixtures/make-fixtures.py --out /tmp/svndock-fixtures --scenario all
"""
import argparse, json, os, random, shutil, sqlite3, subprocess, sys, unicodedata
from datetime import datetime, timedelta, timezone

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


def conflicts(out, interrupted=False):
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
    if interrupted:
        # Capture the persisted state of an interrupted directory update without
        # relying on when the process happens to finish. Only this fixture is touched.
        with sqlite3.connect(os.path.join(mine, ".svn", "wc.db")) as database:
            changed = database.execute(
                "UPDATE NODES SET presence = 'incomplete' WHERE local_relpath = 'assets' AND op_depth = 0")
            assert changed.rowcount == 1
    box.write_expected({
        "workingCopy": "wc",
        "textConflicts": ["src/Invoice.java"], "binaryConflicts": ["assets/logo.bin"],
        "propertyConflicts": ["config/app.properties"], "treeConflicts": ["src/Removed.java"],
        "textConflictBlocks": 1, "autoMergedFromTheirs": 1, "autoMergedFromMine": 1,
    })


def mixed_conflict(out):
    """One victim with conflicts in both the file contents and an SVN property."""
    box = Sandbox(out)
    name = "notes.txt"
    seed = box.checkout("seed")
    write(os.path.join(seed, name), "Heading\nbase content\nFooter\n")
    box.svn("add", "-q", name, cwd=seed)
    box.svn("propset", "-q", "owner", "team-base", name, cwd=seed)
    box.commit(seed, "base")
    theirs, mine = box.checkout("theirs"), box.checkout("wc")
    write(os.path.join(theirs, name), "Heading\nremote content\nFooter\n")
    box.svn("propset", "-q", "owner", "team-remote", name, cwd=theirs)
    box.commit(theirs, "update both contents and owner")
    write(os.path.join(mine, name), "Heading\nlocal content\nFooter\n")
    box.svn("propset", "-q", "owner", "team-local", name, cwd=mine)
    box.svn("update", "--accept", "postpone", cwd=mine)
    box.write_expected({"workingCopy": "wc", "path": name, "property": "owner"})


def blame_long(out):
    """A tracked file whose final columns are well outside the initial viewport."""
    box = Sandbox(out)
    wc = box.checkout("wc")
    name = "settings.txt"
    text = "header\n" + "formatter = " + ("column_" * 62) + "\t行末\nfooter\n"
    write(os.path.join(wc, name), text)
    box.svn("add", "-q", name, cwd=wc)
    box.commit(wc, "add the long settings line")
    write(os.path.join(wc, name), text.replace("footer", "updated footer"))
    box.commit(wc, "update the footer")
    box.write_expected({"workingCopy": "wc", "path": name})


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


def merge_layout(out, size=2000, conflict_count=20):
    """Two text conflicts, including one document with evenly separated conflict blocks."""
    box = Sandbox(out)
    seed = box.checkout("seed")
    target, next_target = "src/Rules.txt", "src/RulesAgain.txt"
    base = [f"rule {index:04d} = keep" for index in range(size)]
    base[4] = "rule 0004 = " + ("宽字符 · " * 36 + "last" if size == 2000 else "校验中文 · exact match")
    write(os.path.join(seed, target), "\n".join(base) + "\n")
    write(os.path.join(seed, next_target), "previous\n")
    box.svn("add", "-q", "src", cwd=seed)
    box.commit(seed, "base")
    mine, theirs = box.checkout("wc"), box.checkout("theirs")
    local, incoming = base.copy(), base.copy()
    for index in range(conflict_count):
        position = (2 * index + 1) * size // (2 * conflict_count)
        local[position] = f"rule {position:04d} = use local policy"
        incoming[position] = f"rule {position:04d} = use repository policy"
    local[8] = "rule 0008 = keep local comment"
    incoming[2] = "rule 0002 = apply upstream default"
    if size == 2000:
        for position in range(12, size, 12):
            if local[position] == base[position]:
                local[position] += "  # local note"
    for wc, lines, second in [(mine, local, "local"), (theirs, incoming, "repository")]:
        write(os.path.join(wc, target), "\n".join(lines) + "\n")
        write(os.path.join(wc, next_target), second + "\n")
    box.commit(theirs, "incoming rules")
    box.svn("update", "--accept", "postpone", cwd=mine, check=False)
    box.write_expected({"workingCopy": "wc", "textConflicts": [target, next_target],
                        "textConflictBlocks": conflict_count, "lineCount": size})


def merge_encoding(out):
    box = Sandbox(out)
    seed = box.checkout("seed")
    target = "价格规则.txt"

    def encoded(lines):
        return ("\r\n".join(lines) + "\r\n").encode("gb18030")

    base = ["订单规则", "需要对账", "审核通过", "默认价格"]
    write(os.path.join(seed, target), encoded(base))
    box.svn("add", "-q", "--", target, cwd=seed)
    box.svn("propset", "-q", "svn:mime-type", "text/plain", "--", target, cwd=seed)
    box.commit(seed, "base")
    mine, theirs = box.checkout("wc"), box.checkout("theirs")
    write(os.path.join(mine, target), encoded(["订单规则", "本地对账", "审核通过", "默认价格"]))
    write(os.path.join(theirs, target), encoded(["订单规则", "上游对账", "审核通过", "按版本定价"]))
    box.commit(theirs, "incoming prices")
    box.svn("update", "--accept", "postpone", cwd=mine, check=False)
    write(os.path.join(out, "expected-merge.txt"), encoded(["订单规则", "本地对账", "审核通过", "按版本定价"]))
    box.write_expected({"workingCopy": "wc", "textConflicts": [target], "textConflictBlocks": 1})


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


def dump_record(output, headers, properties=None, contents=None):
    payload = bytearray()
    if properties is not None:
        for key, value in properties.items():
            key, value = key.encode("utf-8"), value.encode("utf-8")
            payload.extend(b"K %d\n%s\nV %d\n%s\n" % (len(key), key, len(value), value))
        payload.extend(b"PROPS-END\n")
        headers.append(("Prop-content-length", len(payload)))
    if contents is not None:
        data = contents.encode("utf-8") if isinstance(contents, str) else contents
        headers.append(("Text-content-length", len(data)))
        payload.extend(data)
    if properties is not None or contents is not None:
        headers.append(("Content-length", len(payload)))
    for key, value in headers:
        output.write(f"{key}: {value}\n".encode("utf-8"))
    output.write(b"\n" + payload + b"\n\n")


def history(out, head=1000):
    """Load one SVN dump rather than starting a process per revision."""
    box = Sandbox(out)
    package = "com.example.commerce.orders.services.expiration.internal.jobs"
    java = "app/src/main/java/" + package.replace(".", "/")
    old = java + "/LegacyOrderExpirationJob.java"
    copied = java + "/FallbackExpirationJob.java"
    moved = java + "/OrderExpirationReconciliationJob.java"
    policy = java + "/OrderExpirationPolicy.java"
    lock = java + "/LockConfig.java"
    config = "app/src/main/resources/application.yml"
    binary = "fixtures/sample.bin"
    deleted = "docs/RetiredGuide.md"
    notes = "notes/RevisionNotes.txt"
    needle = "notes/DirectLookup.txt"
    base = head - 3
    authors = ["林·北栈", "周·南舟", "顾·青禾", "沈·松岚"]
    author = "祁·西桥"
    end = datetime(2026, 11, 29, 10, tzinfo=timezone.utc)
    messages = {
        1: "导入订单服务示例",
        2: "按订单状态筛选过期任务",
        3: "复制过期任务作为备用计划",
        4: "移动订单过期任务到对账入口",
        5: "为过期策略记录维护团队",
        123: "补充修订定位样例",
        base: "修复订单过期任务重复执行\n多实例部署时增加分布式锁，并调整超时窗口。",
        base + 1: "删除旧版部署指南，替换二进制样本",
        base + 2: "为过期任务增加处理记录",
        head: "记录本轮订单服务校验结果",
    }

    def job(name, body):
        return (java_source(package, name, 14, eol="\n")
                .replace(b", Map<String, Object> params", b"")
                .replace(b'        return input + "-3";', body.encode("utf-8")))

    first_job = '        return input + "-3";'
    filtered_job = '        return filterPending(input);'
    locked_job = ('        if (!lock.tryLock("order-expiration")) {\n'
                  '            return input;\n'
                  '        }\n'
                  '        return filterPending(input);')
    work = os.path.join(box.root, "history.dump")
    with open(work, "wb") as output:
        output.write(b"SVN-fs-dump-format-version: 2\n\n")

        def node(path, action, kind=None, content=None, props=None, copy=None):
            headers = [("Node-path", "trunk" + ("/" + path if path else ""))]
            if kind is not None:
                headers.append(("Node-kind", kind))
            headers.append(("Node-action", action))
            if copy is not None:
                source, revision = copy
                headers.extend([("Node-copyfrom-rev", revision), ("Node-copyfrom-path", "trunk/" + source)])
            dump_record(output, headers, props, content)

        for number in range(head + 1):
            date = end - timedelta(hours=3 * (head - number))
            properties = {"svn:date": date.strftime("%Y-%m-%dT%H:%M:%S.000000Z")}
            if number:
                properties["svn:author"] = author if number == 123 else authors[number % len(authors)]
                properties["svn:log"] = messages.get(number, f"维护订单服务示例 · 第 {number} 次校验")
            dump_record(output, [("Revision-number", number)], properties)
            if number == 0:
                continue
            if number == 1:
                directories = {""}
                for file in (old, policy, config, binary, deleted, notes):
                    parent = os.path.dirname(file)
                    while parent:
                        directories.add(parent)
                        parent = os.path.dirname(parent)
                for directory in sorted(directories):
                    node(directory, "add", "dir")
                node(old, "add", "file", job("LegacyOrderExpirationJob", first_job))
                node(policy, "add", "file", java_source(package, "OrderExpirationPolicy", 3, eol="\n"))
                node(config, "add", "file", "order:\n  expirationMinutes: 30\n")
                node(binary, "add", "file", bytes(range(256)), {"svn:mime-type": "application/octet-stream"})
                node(deleted, "add", "file", "# 旧版部署指南\n")
                node(notes, "add", "file", "Revision 1\n")
            elif number == 2:
                node(old, "change", "file", job("LegacyOrderExpirationJob", filtered_job))
            elif number == 3:
                node(copied, "add", "file", job("FallbackExpirationJob", filtered_job), copy=(old, 2))
            elif number == 4:
                node(moved, "add", "file", job("OrderExpirationReconciliationJob", filtered_job), copy=(old, 2))
                node(old, "delete")
            elif number == 5:
                node(policy, "change", "file", props={"owner": "order-team"})
            elif number == 123:
                node(needle, "add", "file", "direct revision lookup\n")
            elif number == base:
                node(moved, "change", "file", job("OrderExpirationReconciliationJob", locked_job))
                node(lock, "add", "file", java_source(package, "LockConfig", 5, eol="\n"))
                node(config, "change", "file", "order:\n  expirationMinutes: 45\n  lock: true\n")
            elif number == base + 1:
                node(binary, "change", "file", bytes(reversed(range(256))) * 2)
                node(deleted, "delete")
            elif number == base + 2:
                node(moved, "change", "file", job("OrderExpirationReconciliationJob", locked_job)
                     .replace(b"        return filterPending(input);", b"        return record(filterPending(input));"))
            else:
                node(notes, "change", "file", f"Revision {number}\n")

    with open(work, "rb") as data:
        subprocess.run([SVNADMIN, "load", "--quiet", "--no-flush-to-disk", box.repo], stdin=data, check=True)
    os.remove(work)
    box.svn("checkout", "-q", "-r", str(base), box.url + "/trunk", os.path.join(box.root, "wc"))
    box.write_expected({
        "workingCopy": "wc", "head": head, "base": base, "detailPaths": [moved, lock, config],
        "source": old, "copy": copied, "moved": moved, "sourceRevision": 2, "copyRevision": 3, "moveRevision": 4,
        "propertyPath": policy, "propertyRevision": 5, "binaryPath": binary, "deletedPath": deleted,
        "fileRevisions": [base + 2, base, 4, 2, 1], "lookupRevision": 123, "lookupAuthor": author,
        "lookupPath": needle, "lookupMessage": messages[123], "detailMessage": messages[base],
    })


SCENARIOS = {"eol-noise": eol_noise, "conflicts": conflicts, "conflicts-mixed": mixed_conflict, "missing": missing,
             "unicode": unicode_and_encodings, "incoming": incoming, "history": history, "merge-layout": merge_layout,
             "merge-encoding": merge_encoding, "blame-long": blame_long}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", required=True, help="directory that receives one sub-directory per scenario")
    parser.add_argument("--scenario", default="all", choices=["all", *SCENARIOS])
    parser.add_argument("--small", action="store_true", help="generate a smaller eol-noise, history, or merge-layout fixture")
    parser.add_argument("--interrupted", action="store_true", help="leave an incomplete directory in the conflicts fixture")
    args = parser.parse_args()
    for name, build in SCENARIOS.items():
        if args.scenario not in ("all", name):
            continue
        target = os.path.join(args.out, name)
        if name == "eol-noise" and args.small:
            build(target, files=120, flipped=100, real=3)
        elif name == "history" and args.small:
            build(target, head=130)
        elif name == "conflicts":
            build(target, interrupted=args.interrupted)
        elif name == "merge-layout" and args.small:
            build(target, size=48, conflict_count=2)
        else:
            build(target)
        print("created", target)


if __name__ == "__main__":
    sys.exit(main())

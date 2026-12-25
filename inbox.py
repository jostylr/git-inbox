#!/usr/bin/env python3
"""Send a local branch review or thread notification to Git Inbox."""
import argparse
from datetime import datetime, timezone
from contextlib import contextmanager
import errno
import fcntl
import hashlib
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import time
import uuid

sys.dont_write_bytecode = True  # Keep bundled helpers and their signature intact.
from request import ROOT, ROOTS, QUEUE, SHARED, folder_for, folder_id, queues


def require(ok, message):
    if not ok:
        raise ValueError(message)


def check_dir(folder, create=False):
    require(folder.parent.resolve() == folder.parent, "Indirect queue parent")
    if create:
        folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    info = folder.lstat()
    require(stat.S_ISDIR(info.st_mode) and stat.S_IMODE(info.st_mode) == 0o700
            and info.st_uid == os.getuid(), f"Expected an owned, private directory at {folder}")


def put(path, data):
    check_dir(path.parent, True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
        tmp.write(data)
    try:
        os.link(tmp.name, path)
    finally:
        Path(tmp.name).unlink(missing_ok=True)


def clean(value, limit, label, multiline=False):
    value = value.strip()
    lines = value.split("\n") if multiline else [value]
    require(value and len(value.encode()) <= limit and all(not s or s.isprintable() for s in lines),
            f"Invalid {label}. Use printable text up to {limit} UTF-8 bytes.")
    return value


def git(repo, *args, alternate=None):
    env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
    env['GIT_NO_LAZY_FETCH'] = '1'
    env['GIT_NO_REPLACE_OBJECTS'] = '1'
    if alternate:
        env['GIT_ALTERNATE_OBJECT_DIRECTORIES'] = alternate
    return subprocess.check_output(
        ["/usr/bin/git", "--no-optional-locks", "--literal-pathspecs",
         "-c", "core.fsmonitor=false", *args], cwd=repo, text=True,
        env=env).strip()


def destinations(root):
    return (QUEUE, SHARED) if root == ROOT else queues(root)


def address(repo, primary):
    root = folder_for(repo, ROOT)
    relative = str(repo.relative_to(root))
    return relative if root == primary else "//" + folder_id(root) + "/" + relative


def member(repo, branch, primary=False, owner=None):
    repo = Path(repo).expanduser().resolve(strict=True)
    rel = address(repo, owner or ROOT)
    require((repo/".git").exists() and git(repo, "rev-parse", "--show-toplevel") == str(repo),
            "Select a repository root inside the configured repository folder.")
    if not branch:
        branch = git(repo, "branch", "--show-current")
    base = git(repo, "rev-parse", "--verify", "refs/heads/main^{commit}")
    if branch == "main" and primary:
        return dict(repo=str(rel), base=base, branch="main", head=base)
    require(branch and branch != "main" and not branch.startswith("-")
            and git(repo, "check-ref-format", "--branch", branch) == branch,
            "Specify a local feature branch.")
    head = git(repo, "rev-parse", "--verify", "refs/heads/" + branch + "^{commit}")
    require(git(repo, "rev-list", "--count", base + ".." + head) != "0",
            f"No new commits in {rel} on {branch}.")
    return dict(repo=str(rel), base=base, branch=branch, head=head)


BUNDLE_LIMIT = 128 * 1024 * 1024


def package(target, path, branch, clone, files, owner=None):
    """Queue a single named ref or HEAD. The app never opens the source clone."""
    repo = Path(target).expanduser().resolve(strict=True)
    rel = address(repo, owner or ROOT)
    require((repo / ".git").exists() and
            git(repo, "rev-parse", "--show-toplevel") == str(repo),
            "Choose the original repository inside the configured repository folder.")
    base = git(repo, "rev-parse", "--verify", "refs/heads/main^{commit}")
    source = Path(path).expanduser().resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="inbox-package-") as tmp:
        archive = Path(tmp) / "source.bundle"
        if clone:
            require(source != repo and (source / ".git").exists() and
                    git(source, "rev-parse", "--show-toplevel") == str(source),
                    "Use a separate clone with committed changes.")
            name = branch or git(source, "branch", "--show-current")
            if name and name != "HEAD":
                require(not name.startswith("-") and git(source,"check-ref-format","--branch",name) == name,
                        "Select a local branch in the clone.")
                ref = "refs/heads/" + name
            else:
                ref = "HEAD"
            # A clone made before main advanced might lack the new tip. Read it
            # as an alternate for this subprocess only. Never write the target.
            objects = git(repo, "rev-parse", "--path-format=absolute", "--git-path", "objects")
            require(":" not in objects, "Unsupported object directory name.")
            git(source, "bundle", "create", str(archive), ref, "^" + base, alternate=objects)
            if git(source, "status", "--porcelain", "--ignore-submodules=all"):
                print("Only committed changes are in the bundle. The clone has local edits.", file=sys.stderr)
        else:
            require(source.is_file() and source.stat().st_size <= BUNDLE_LIMIT,
                    "Expected a regular Git bundle up to 128 MiB.")
            archive.write_bytes(source.read_bytes())
        require(0 < archive.stat().st_size <= BUNDLE_LIMIT, "Use a smaller incremental bundle (128 MiB max).")
        heads = git(repo, "bundle", "list-heads", str(archive)).splitlines()
        require(len(heads) == 1, "Supply a bundle containing one branch or HEAD. Avoid --all.")
        tip, ref = heads[0].split(" ", 1)
        require(ref.startswith("refs/heads/") or ref == "HEAD", "Expected a local branch or HEAD.")
        name = ref[len("refs/heads/"):] if ref != "HEAD" else "HEAD"
        require(not branch or name == branch, "Bundle branch differs from --branch.")
        require(tip != base and len(tip) == len(base), "Check bundle revision and repository.")
        data = archive.read_bytes()
        digest = hashlib.sha256(data).hexdigest()
        files[digest] = data
        require(sum(map(len, files.values())) <= BUNDLE_LIMIT, "Split bundles into smaller requests.")
        return dict(repo=str(rel), base=base, branch=name, head=tip, bundle=digest)


def publish(folder, name, data, files, predecessor=None):
    created = []
    try:
        for digest, payload in files.items():
            archive = folder / (name + "." + digest + ".bundle")
            put(archive, payload)
            created.append(archive)
        put(folder / name, data)
        if predecessor:
            old, digest = predecessor
            created.append(folder / name)
            close_review(old, digest, "Superseded by " + Path(name).stem)
    except BaseException:
        # A signal or cleanup error can arrive just after the receipt was linked.
        # Once it points to this replacement the decision is final.
        if predecessor and folder / name in created:
            receipt = old.with_suffix(".inbox.result")
            if receipt.exists() and json.loads(receipt.read_bytes()) == dict(
                    digest=digest, result="Superseded by " + Path(name).stem):
                return
        for path in reversed(created):
            path.unlink(missing_ok=True)
        raise


def submit(args):
    files = {}
    members = []
    owner = (folder_for(Path(args.primary).expanduser(), ROOT) if args.command == "review"
             else folder_for(Path.cwd(), ROOT, required=False))
    queue, shared = destinations(owner)
    if args.command == "review":
        members = [member(path, branch, owner=owner) for path, branch in args.include]
        for path, clone in getattr(args, "include_clone", []):
            members.append(package(path, clone, None, True, files, owner))
        for path, archive in getattr(args, "include_bundle", []):
            members.append(package(path, archive, None, False, files, owner))
        clone = getattr(args, "from_clone", None)
        archive = getattr(args, "bundle", None)
        if clone or archive:
            members.append(package(args.primary, clone or archive, args.branch, bool(clone), files, owner))
        else:
            members.append(member(args.primary, args.branch, True, owner))
        require(len(members) <= 32 and len({m["repo"].casefold() for m in members}) == len(members),
                "Choose up to 32 distinct repositories.")
        require(files or len(members) > 1 or members[-1]["branch"] != "main", "Select a feature branch.")
        title = clean(args.title, 200, "title")
        body = args.description if args.description is not None else Path(args.description_file).read_text()
    else:
        title = args.kind
        body = args.message
    item = dict(kind="bundle" if files else args.command, thread=clean(args.thread, 180, "thread"),
                title=title, text=clean(body, 16000, "description", True),
                date=datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"), members=members)
    prior = getattr(args, "supersede", None)
    if prior is not None:
        item["supersedes"] = str(uuid.UUID(prior))
    data = json.dumps(item, ensure_ascii=False).encode()
    require(len(data) <= 131072, "Request too large.")
    name = str(uuid.uuid4()) + ".inbox"
    if prior is not None:
        # Build the complete replacement before taking the original's decision lock.
        with pending_review(prior, item["thread"]) as (old, original, digest):
            require(old.parent in (queue, shared) and
                    original["members"][-1]["repo"] == members[-1]["repo"],
                    "Keep the same primary repository and workspace when superseding.")
            require(not args.shared or old.parent == shared,
                    "Replacement stays in the original queue. Omit --shared.")
            publish(old.parent, name, data, files, (old, digest))
            return old.parent/name
    folder = shared if args.shared else queue
    try:
        publish(folder, name, data, files)
    except OSError as e:
        if args.shared or e.errno not in (errno.EPERM, errno.EACCES, errno.EROFS):
            raise
        folder = shared
        publish(folder, name, data, files)
    return folder/name


def lookup(key):
    name = str(uuid.UUID(key)) + ".inbox"
    folders = [QUEUE, SHARED]
    if ROOT == ROOTS[0]:
        for root in ROOTS[1:]:
            folders.extend(queues(root))
    for folder in folders:
        try:
            check_dir(folder)
            file = folder/name
            i = file.lstat()
        except (FileNotFoundError, PermissionError):
            continue
        require(stat.S_ISREG(i.st_mode) and i.st_size <= 131072, "Invalid request file")
        data = file.read_bytes()
        return file, json.loads(data), hashlib.sha256(data).hexdigest()
    raise ValueError("Request not found in the configured queues.")


@contextmanager
def pending_review(key, thread=None):
    file, item, digest = lookup(key)
    require(item["kind"] in ("review", "bundle") and item.get("members"),
            "Expected a branch or bundle review. Use resolve for notices.")
    require(thread is None or item["thread"] == thread, "Different thread label.")
    # Git Inbox takes this same lock from approval through writing its receipt.
    with os.fdopen(os.open(file, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as handle:
        try:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError("Review is busy. Check its status before retrying.") from None
        require(os.path.samestat(os.fstat(handle.fileno()), file.lstat()) and
                hashlib.sha256(handle.read(131073)).hexdigest() == digest, "Request changed.")
        require(not os.path.lexists(str(file) + ".result"),
                "Review already closed. Check its status before submitting a new review.")
        yield file, item, digest


def close_review(file, digest, result):
    require(hashlib.sha256(file.read_bytes()).hexdigest() == digest, "Request changed.")
    # put links a fully written file without ever replacing an existing decision.
    put(file.with_suffix(".inbox.result"), json.dumps(dict(digest=digest, result=result)).encode())


def retract(key, thread=None, reason=None):
    result = "Retracted" + (" · " + clean(reason, 500, "reason") if reason is not None else "")
    with pending_review(key, thread) as (file, _, digest):
        close_review(file, digest, result)
    return result


def decision(key, resolve):
    file, item, digest = lookup(key)
    receipt = file.with_suffix(".inbox.result")
    if resolve:
        require(item["kind"] == "notify", "Only notifications may be resolved by a thread.")
        try:
            put(receipt, json.dumps(dict(digest=digest, result="Resolved")).encode())
        except FileExistsError:
            pass
    if not receipt.exists():
        return "Pending"
    i = receipt.lstat()
    require(stat.S_ISREG(i.st_mode) and i.st_size < 65536, "Invalid receipt")
    result = json.loads(receipt.read_bytes())
    require(result["digest"] == digest, "Changed request or stale receipt")
    return result["result"]


def ping(shared):
    owner = folder_for(Path.cwd(), ROOT, required=False)
    folder = destinations(owner)[int(shared)]
    probe = folder / (str(uuid.uuid4()) + ".probe")
    reply = probe.with_suffix(".probe.result")
    put(probe, b"ping")
    try:
        until = time.monotonic() + 9
        while time.monotonic() < until:
            if reply.exists():
                info = reply.lstat()
                require(stat.S_ISREG(info.st_mode) and 0 < info.st_size <= 128, "Invalid probe reply")
                print(reply.read_text().strip(), "is watching", folder)
                return
            time.sleep(0.2)
        raise ValueError(f"No response from {folder}. Check that Git Inbox 0.7 or newer is open and idle on this Mac.")
    finally:
        probe.unlink(missing_ok=True)
        reply.unlink(missing_ok=True)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    commands = ap.add_subparsers(dest="command", required=True)
    probe = commands.add_parser("ping", help="check the app and queue without running Git")
    probe.add_argument("--shared", action="store_true")
    cancel = commands.add_parser("retract", help="Withdraw a pending branch or bundle review")
    cancel.add_argument("id")
    cancel.add_argument("--thread", help="verify the original thread label")
    cancel.add_argument("--reason", help="short explanation for history")
    proposal = commands.add_parser("review", help="Propose merging committed local branches into main")
    proposal.add_argument("--supersede", metavar="UUID", help="replace a pending review in its queue")
    replace = commands.add_parser("supersede", help="Replace a pending review with a new one")
    replace.add_argument("supersede", metavar="UUID", help="pending review to replace")
    replace.set_defaults(command="review")
    for review in (proposal, replace):
        review.add_argument("primary", help="repository root that receives HISTORY.md")
        review.add_argument("--branch", help="primary feature branch, default current. Use main for a pins-only umbrella")
        review.add_argument("--include", nargs=2, metavar=("REPO", "BRANCH"), action="append", default=[])
        source = review.add_mutually_exclusive_group()
        source.add_argument("--from-clone", help="package a separate clone's current branch or --branch")
        source.add_argument("--bundle", help="copy an existing single-branch Git bundle")
        review.add_argument("--include-clone", nargs=2, metavar=("TARGET", "CLONE"), action="append", default=[])
        review.add_argument("--include-bundle", nargs=2, metavar=("TARGET", "FILE"), action="append", default=[])
        review.add_argument("--title", required=True)
        desc = review.add_mutually_exclusive_group(required=True)
        desc.add_argument("--description", "-m")
        desc.add_argument("--description-file")
    notice = commands.add_parser("notify", help="Ask for attention without granting permissions")
    notice.add_argument("--kind", choices=["input", "access"], default="input")
    notice.add_argument("message")
    for command in (proposal, replace, notice):
        command.add_argument("--thread", required=True, help="readable conversation name")
        command.add_argument("--shared", action="store_true")
    for name in ("resolve", "status"):
        commands.add_parser(name).add_argument("id")
    args = ap.parse_args()
    try:
        if args.command == "ping":
            ping(args.shared)
        elif args.command == "retract":
            print(retract(args.id, args.thread, args.reason))
        elif args.command in ("review", "notify"):
            file = submit(args)
            print("Queued", file.stem)
            print(file)
            if getattr(args, "supersede", None):
                print("Superseded", args.supersede)
        else:
            print(decision(args.id, args.command == "resolve"))
    except (ValueError, KeyError, OSError, subprocess.CalledProcessError) as e:
        ap.exit(1, str(e) + "\n")


if __name__ == "__main__":
    main()

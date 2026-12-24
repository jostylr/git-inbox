#!/usr/bin/env python3
"""Place a proposal in Git Inbox. No staging, commits, network or app launching."""
import argparse
import json
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import errno
import pwd
import stat
import tempfile
import uuid

LEGACY = (Path.home() / "ai-repos").resolve()
SETTINGS = Path.home() / ".config/git-inbox/settings.json"


def workspaces(path):
    try:
        data = json.loads(path.read_bytes())
    except FileNotFoundError:
        return (LEGACY,)
    roots = []
    for raw in [data["root"], *(data.get("additionalRoots") or [])]:
        root = Path(raw)
        if (not root.is_absolute() or root in (Path("/"), Path.home())
                or ".." in root.parts or str(root) != raw or raw.startswith("//")
                or any(root == other or root in other.parents or other in root.parents for other in roots)):
            raise ValueError("Check the repository folders in Git Inbox settings.")
        roots.append(root)
    return tuple(roots)


def folder_id(root):
    return hashlib.sha256(str(root).encode()).hexdigest()[:16]


def queues(root):
    key = folder_id(root)
    suffix = "" if root == LEGACY else "-" + key
    # Resolve the system /tmp alias, never the private inbox itself.
    shared = Path("/tmp").resolve() / ("git-inbox-" + pwd.getpwuid(os.getuid()).pw_name + suffix)
    queue = (SETTINGS.parent / "queues" / key if (root / ".git").exists()
             else root / "tmp/git-inbox")
    return queue, shared


ROOTS = workspaces(SETTINGS)
ROOT = ROOTS[0]
QUEUE, SHARED = queues(ROOT)


def folder_for(path, primary=ROOT, required=True):
    path = Path(path).resolve()
    roots = ROOTS if primary == ROOT else (primary,)
    for root in roots:
        if (path == root or root in path.parents) and root.is_dir() and root.resolve() == root:
            return root
    if not required:
        return next((r for r in roots if r.is_dir() and r.resolve() == r), primary)
    raise ValueError("Select a repository inside an allowed folder in Git Inbox settings.")


def publish(queue, payload):
    if queue.parent.resolve() != queue.parent:
        raise ValueError("Queue parent cannot be a symlink")
    queue.mkdir(parents=True, exist_ok=True, mode=0o700)
    info = queue.lstat()
    if (not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid()
            or stat.S_IMODE(info.st_mode) != 0o700):
        raise ValueError(f"Unsafe queue {queue}. Expected an owned private directory (0700).")
    target = queue / (str(uuid.uuid4()) + ".json")
    with tempfile.NamedTemporaryFile(dir=queue, delete=False) as tmp:
        tmp.write(payload)
    try:
        os.replace(tmp.name, target)
    finally:
        Path(tmp.name).unlink(missing_ok=True)
    return target


def submit(args, root=None, queue=None):
    if getattr(args, "dry_run", False) and args.action != "push":
        raise ValueError("--dry-run applies only to push")
    repo = Path(args.repo).resolve(strict=True)
    if root is None:
        root = folder_for(repo)
        queue, shared = queues(root)
    else:
        shared = SHARED
        queue = queue or queues(root)[0]
    rel = repo.relative_to(root)
    if not (repo / ".git").exists():
        raise ValueError("Select a Git repository inside the configured repository folder")

    def git(*argv):
        return subprocess.check_output(
            ["/usr/bin/git", "--no-optional-locks", "--literal-pathspecs",
             "-c", "core.fsmonitor=false", *argv], cwd=repo)

    ref = git("symbolic-ref", "HEAD").decode().rstrip("\n")
    if not ref.startswith("refs/heads/"):
        raise ValueError("Select a local branch")
    branch = ref[len("refs/heads/"):]
    head = git("for-each-ref", "--format=%(objectname)", ref).strip()
    files = []
    if args.action == "commit":
        if not args.message or not args.message.strip() or len(args.message) > 4000:
            raise ValueError("Supply a commit message of 1–4000 characters with -m")
        if bool(args.paths) == args.all:
            raise ValueError("Specify repository-relative files/directories or --all")
        for path in args.paths:
            if Path(path).is_absolute() or ".." in Path(path).parts:
                raise ValueError("Paths must be relative to the repository")
        entries = git("status", "--porcelain=v1", "-z", "--untracked-files=all",
                      "--no-renames", "--ignore-submodules=dirty", "--", *args.paths)
        files = sorted({item[3:].decode() for item in entries.split(b"\0") if item})
        if not 1 <= len(files) <= 1000:
            raise ValueError("Select between 1 and 1000 changed files")
    elif args.paths or args.all or args.message or not head:
        raise ValueError(f"{args.action} needs a committed branch and no file or message arguments")
    data = dict(repo=str(rel), action="push-dry-run" if getattr(args, "dry_run", False) else args.action, message=args.message or "",
                branch=branch, head=head.decode().strip(), files=files)
    payload = json.dumps(data, ensure_ascii=False).encode()
    if len(payload) > 262144 or any(
            not s.isprintable() for s in [str(rel), branch, *files, *data["message"].split("\n")]):
        raise ValueError("Unsupported request size or control character")
    if getattr(args, "shared", False):
        return publish(shared, payload)
    try:
        return publish(queue, payload)
    except OSError as error:
        if error.errno not in (errno.EACCES, errno.EPERM, errno.EROFS):
            raise
        return publish(shared, payload)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["commit", "push", "fetch", "pull", "merge", "sync"])
    parser.add_argument("repo", help="repository root")
    parser.add_argument("paths", nargs="*", help="paths relative to the repository root")
    parser.add_argument("-m", "--message")
    parser.add_argument("--dry-run", action="store_true", help="request a GitHub push test only, without updating any refs")
    parser.add_argument("--shared", action="store_true", help="send to the private per-user inbox under /tmp")
    parser.add_argument("--all", action="store_true", help="list all current changes for review")
    try:
        print("Queued for manual review:", submit(parser.parse_intermixed_args()))
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))


if __name__ == "__main__":
    main()

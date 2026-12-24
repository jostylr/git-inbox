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


def workspace(path):
    try:
        data = json.loads(path.read_bytes())
    except FileNotFoundError:
        return LEGACY
    root = Path(data["root"])
    if (not root.is_absolute() or root in (Path("/"), Path.home())
            or not root.is_dir() or root.resolve() != root):
        raise ValueError("Choose an existing repository folder in Git Inbox settings.")
    return root


ROOT = workspace(SETTINGS)
QUEUE = ROOT / "tmp/git-inbox"
# Resolve the system /tmp alias on macOS, never the private inbox itself.
SUFFIX = "" if ROOT == LEGACY else "-" + hashlib.sha256(str(ROOT).encode()).hexdigest()[:16]
SHARED = Path("/tmp").resolve() / ("git-inbox-" + pwd.getpwuid(os.getuid()).pw_name + SUFFIX)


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


def submit(args, root=ROOT, queue=QUEUE):
    if getattr(args, "dry_run", False) and args.action != "push":
        raise ValueError("--dry-run applies only to push")
    repo = Path(args.repo).resolve(strict=True)
    rel = repo.relative_to(root)
    if not rel.parts or not (repo / ".git").exists():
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
        return publish(SHARED, payload)
    try:
        return publish(queue, payload)
    except OSError as error:
        if queue != QUEUE or error.errno not in (errno.EACCES, errno.EPERM, errno.EROFS):
            raise
        return publish(SHARED, payload)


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

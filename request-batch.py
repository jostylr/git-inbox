#!/usr/bin/env python3
"""Propose component dry runs, then live pushes, then the umbrella, in Git Inbox.

Run from the umbrella root. Supply its component paths explicitly.
This process only reads Git and writes proposals. Keep it running until
the umbrella review appears. It never approves, commits, or pushes.
"""
import argparse
import hashlib
import json
from pathlib import Path
import stat
import subprocess
import sys
import time
import uuid

sys.dont_write_bytecode = True  # Keep bundled helpers and their signature intact.
from request import folder_for, publish, queues

ROOT = folder_for(Path.cwd(), required=False)
QUEUE, _ = queues(ROOT)


def require(ok, message):
    if not ok:
        raise ValueError(message)


def git(repo, *args):
    return subprocess.check_output(
        ["/usr/bin/git", "--no-optional-locks", "-C", str(repo), *args],
        text=True).strip()


def proposal(repo, action, guided=False):
    relative = str(repo.relative_to(ROOT))
    require((repo / ".git").exists(), "Choose a repository inside the configured repository folder.")
    branch = git(repo, "symbolic-ref", "--short", "HEAD")
    head = git(repo, "rev-parse", "HEAD")
    base = git(repo, "rev-parse", "refs/remotes/origin/" + branch)
    target = git(repo, "remote", "get-url", "--push", "--all", "origin")
    require(target == git(repo, "remote", "get-url", "--all", "origin")
            and target.startswith("git@github.com:") and "\n" not in target,
            f"Check the origin URLs for {relative}.")
    require(git(repo, "config", "--type=bool", "--default=false", "--get",
                "remote.origin.mirror") == "false", "Mirror remotes are unsupported.")
    require(head != base and git(repo, "merge-base", base, head) == base,
            f"{relative} needs a fast-forward push from the cached base.")
    return dict(repo=relative, branch=branch, head=head, expectedBase=base,
                expectedTarget=target, action=action, files=[], message="", guided=guided)


def prepare(parent, names):
    parent = parent.resolve(strict=True)
    umbrella = proposal(parent, "push-dry-run", True)
    require(2 <= len(names) <= 64, "Supply 2 to 64 component paths.")
    components = []
    for name in names:
        child = (parent / name).resolve(strict=True)
        rel = str(child.relative_to(parent))
        require(rel == name and rel != ".", "Supply normalized component paths.")
        item = proposal(child, "push-dry-run")
        line = git(parent, "ls-tree", umbrella["head"], "--", rel)
        require(line == "160000 commit " + item["head"] + "\t" + rel,
                f"The umbrella does not pin the current revision of {name}.")
        components.append(item)
    require(len(set(p["expectedTarget"].lower() for p in components + [umbrella]))
            == len(names) + 1, "Use distinct destinations.")
    return components, umbrella


def queue(items):
    for p in items:
        require(proposal(ROOT / p["repo"], p["action"], p["guided"]) == p,
                "Branch or destination changed. Check " + p["repo"])
    for f in QUEUE.glob("*.json"):
        if not f.with_suffix(".json.result").exists():
            require(json.loads(f.read_bytes()).get("repo") not in {p["repo"] for p in items},
                    "An earlier request is still pending. Check " + f.name)
    tickets = []
    for p in items:
        payload = json.dumps(p).encode()
        path = publish(QUEUE, payload)
        tickets.append((path, path.name + hashlib.sha256(payload).hexdigest(), p))
    return tickets


def wait(tickets):
    waiting = list(tickets)
    while waiting:
        for ticket in waiting.copy():
            path, ident, p = ticket
            require(not path.is_symlink() and
                    path.name + hashlib.sha256(path.read_bytes()).hexdigest() == ident,
                    "Ticket changed. Review " + str(path))
            reply = path.with_suffix(".json.result")
            if not reply.exists():
                continue
            attr = reply.lstat()
            require(stat.S_ISREG(attr.st_mode) and attr.st_size < 16384, "Invalid receipt.")
            receipt = json.loads(reply.read_bytes())
            if p["action"] == "push-dry-run":
                expected = ("Dry run passed. Would fast-forward to " + p["head"][:10]
                            + ". Remote unchanged at " + p["expectedBase"][:10] + ".")
            else:
                expected = "Pushed and verified " + p["head"][:10]
            expected += " · " + p["repo"] + " / " + p["branch"]
            require(receipt.get("id") == ident and receipt.get("result") == expected,
                    "Batch paused. Inspect the result for " + p["repo"])
            print(expected, flush=True)
            waiting.remove(ticket)
        if waiting:
            time.sleep(3)


def run(parent, paths):
    parts, umbrella = prepare(parent, paths)
    dry = queue(parts)
    marker = QUEUE / (str(uuid.uuid4()) + ".gitbatch")
    temporary = marker.with_suffix(".tmp")
    with temporary.open("x") as handle:
        json.dump({"ids": [ticket[1] for ticket in dry]}, handle)
    temporary.replace(marker)
    print("Dry runs ready in Git Inbox.", marker.name, flush=True)
    wait(dry)
    live = queue([dict(p, action="push") for p in parts])
    print("Review the live component pushes in Git Inbox.", flush=True)
    wait(live)
    for p in parts:
        repo = ROOT / p["repo"]
        require(git(repo, "rev-parse", "HEAD") == p["head"] and
                git(repo, "remote", "get-url", "--push", "--all", "origin") == p["expectedTarget"],
                "Component changed. Inspect " + p["repo"])
    queue([umbrella])
    print("Umbrella dry run ready. Its live push requires a separate review.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("components", nargs="+", help="submodule paths relative to this umbrella")
    args = parser.parse_args()
    try:
        run(Path.cwd(), args.components)
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        parser.exit(1, str(exc) + "\n")

#!/usr/bin/env python3
"""Install the local Git Inbox workflow in the current user's Codex setup."""
import argparse
import hashlib
import re
from pathlib import Path
import stat
import tempfile

SOURCE = Path(__file__).resolve().parent / "codex"
FILES = ("SKILL.md", "agents/openai.yaml")


def ensure(ok, reason):
    if not ok:
        raise ValueError(reason)


def regular(path):
    ensure(not path.is_symlink(), f"Refusing to replace symlink {path}")
    if not path.exists():
        return None
    ensure(path.is_file(), f"Expected a file at {path}")
    return path.read_bytes()


# Only exact previously shipped files qualify for an unattended migration.
OLD_BLOCK = "a4f3b33348b879f36bdeaf57cea0070e0c9a828b7daff5a595dca89a1a092751"
OLD_SKILLS = {
    "a012d5d0715eea9ce1a218a4ef62a80af87b7b4c7a86cf4579dad363dc943bd8",
    "becb58b83974b25789608d2459bf9054904a15ad8055190547b13318d77868c3",
}


def replace_file(path, before, data):
    if data == before:
        return
    mode = stat.S_IMODE(path.stat().st_mode) if before is not None else 0o600
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as out:
        pending = Path(out.name)
        out.write(data)
    try:
        pending.chmod(mode)
        ensure(regular(path) == before, "Instructions changed during installation. Please run again.")
        pending.replace(path)
    finally:
        pending.unlink(missing_ok=True)


def install(home, check):
    base = home / ".codex"
    config = base / "AGENTS.md"
    skill = home / ".agents/skills/git-inbox"
    block = (SOURCE / "global-instructions.md").read_bytes()
    files = {f: (SOURCE / "git-inbox" / f).read_bytes() for f in FILES}
    ensure("\n" not in str(SOURCE.parent), "Invalid helper folder.")
    files["helpers-path"] = (str(SOURCE.parent) + "\n").encode()
    ensure(files["SKILL.md"].startswith(b"---\nname: git-inbox\n"), "Unexpected skill source")
    ensure(block.startswith(b"<!-- git-inbox:start -->") and block.rstrip().endswith(b"<!-- git-inbox:end -->"), "Incomplete instructions")
    for path in (base, home/".agents", skill.parent, skill, skill/"agents"):
        ensure(not path.is_symlink(), f"Please check existing link {path}")
        ensure(not path.exists() or path.is_dir(), f"Expected a folder at {path}")
    ensure(not (base / "AGENTS.override.md").exists(), "An existing AGENTS.override.md would take precedence. No files changed.")
    before = regular(config)
    original = before or b""
    original.decode("utf-8")
    if b"<!-- git-inbox:" in original:
        match = re.search(br"<!-- git-inbox:start -->.*?<!-- git-inbox:end -->", original, re.S)
        ensure(match and original.count(b"<!-- git-inbox:") == 2,
               "Check the existing Git Inbox instructions. No files overwritten.")
        old = match.group()
        ensure(old == block.rstrip() or hashlib.sha256(old + b"\n").hexdigest() == OLD_BLOCK,
               "Existing Git Inbox guidance differs. No files overwritten.")
        updated = original[:match.start()] + block.rstrip() + original[match.end():]
    else:
        updated = original + (b"\n\n" if original else b"") + block
    ensure(len(updated) <= 32768, "Global instructions would exceed the default size limit.")
    exists = skill.exists()
    prior = {f: regular(skill / f) for f in files}
    if exists:
        ensure(prior["agents/openai.yaml"] == files["agents/openai.yaml"] and
               (prior["SKILL.md"] == files["SKILL.md"] or
                hashlib.sha256(prior["SKILL.md"] or b"").hexdigest() in OLD_SKILLS),
               f"Existing skill differs at {skill}. No files overwritten.")
    if check:
        ensure(exists and before == updated and prior == files, "Git Inbox setup is incomplete.")
    else:
        if not exists:
            skill.parent.mkdir(parents=True, mode=0o700, exist_ok=True)
            with tempfile.TemporaryDirectory(dir=skill.parent) as tmp:
                staging = Path(tmp) / "git-inbox"
                (staging/"agents").mkdir(parents=True,mode=0o700)
                for f,data in files.items():
                    (staging/f).write_bytes(data)
                ensure(not skill.exists(), "Skill destination changed during installation.")
                staging.rename(skill)
        else:
            for f, data in files.items():
                replace_file(skill / f, prior[f], data)
        base.mkdir(mode=0o700, parents=True, exist_ok=True)
        replace_file(config, before, updated)
        return install(home, True)
    print("Verified personal Git Inbox skill:", skill)
    print("Verified global Codex instructions:", config)


if __name__ == "__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="verify existing files without writing")
    args=parser.parse_args()
    try:
        install(Path.home(),args.check)
    except (ValueError,OSError) as exc:
        parser.exit(1,f"Git Inbox setup could not finish. {exc}\n")
    print("For an existing thread, ask it to reread ~/.codex/AGENTS.md and use $git-inbox.")

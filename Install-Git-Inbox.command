#!/usr/bin/env python3
"""Install the local Git Inbox workflow in the current user's Codex setup."""
import argparse
import os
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


def install(home, check):
    base = home / ".codex"
    config = base / "AGENTS.md"
    skill = home / ".agents/skills/git-inbox"
    block = (SOURCE / "global-instructions.md").read_bytes()
    files = {f: (SOURCE / "git-inbox" / f).read_bytes() for f in FILES}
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
        ensure(original.count(block)==1 and original.count(b"<!-- git-inbox:")==2,
               "Existing Git Inbox guidance differs. No files overwritten.")
        updated = original
    else:
        updated = original + (b"\n\n" if original else b"") + block
    ensure(len(updated) <= 32768, "Global instructions would exceed the default size limit.")
    exists = skill.exists()
    if exists:
        ensure(all(regular(skill / f) == data for f,data in files.items()),
               f"Existing skill differs at {skill}. No files overwritten.")
    if check:
        ensure(exists and before == updated, "Git Inbox setup is incomplete.")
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
        if before != updated:
            base.mkdir(mode=0o700, parents=True,exist_ok=True)
            mode = stat.S_IMODE(config.stat().st_mode) if before is not None else 0o600
            with tempfile.NamedTemporaryFile(dir=base, delete=False) as out:
                pending = Path(out.name)
                out.write(updated)
            try:
                pending.chmod(mode)
                ensure(regular(config)==before,"Instructions changed during installation. Please run again.")
                pending.replace(config)
            finally:
                pending.unlink(missing_ok=True)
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

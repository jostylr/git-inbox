"""Install twice in a separate home and verify custom-root requests."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

here = Path.cwd()
with tempfile.TemporaryDirectory(dir=here / ".build") as d:
    home = Path(d)
    env = dict(os.environ, HOME=str(home), PYTHONDONTWRITEBYTECODE="1")

    def run(*args, success=True):
        proc = subprocess.run([sys.executable, "-B", *args], env=env, capture_output=True, text=True)
        assert (proc.returncode == 0) == success, (proc.stdout, proc.stderr)
        return proc.stdout.strip()

    agents = home / ".codex/AGENTS.md"
    agents.parent.mkdir()
    agents.write_text("Existing rules\n")
    installer = here / "Install-Git-Inbox.command"
    run(installer, "--check", success=False)
    run(installer)
    run(installer)
    run(installer, "--check")
    assert agents.read_text().startswith("Existing rules\n")
    assert agents.read_text().count("<!-- git-inbox:start -->") == 1
    folder = home / ".agents/skills/git-inbox"
    assert (folder / "helpers-path").read_text().strip() == str(here)
    (folder / "SKILL.md").write_text("local edits")
    run(installer, success=False)
    assert (folder / "SKILL.md").read_text() == "local edits"
    print("PASS opt-in install, verification, repeated setup and edited guidance preserved")
    root = home / "My Projects"
    repo = root / "sample"
    repo.mkdir(parents=True)
    settings = home / ".config/git-inbox/settings.json"
    settings.parent.mkdir(parents=True)
    settings.write_text(json.dumps({"root": str(root), "owners": []}))
    subprocess.run(["git", "init", "-qb", "main", repo], check=True, env=env)
    subprocess.run(["git", "-C", repo, "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                    "commit", "--allow-empty", "-qm", "base"], check=True, env=env)
    run("request.py", "pull", repo)
    data = json.loads(next((root / "tmp/git-inbox").glob("*.json")).read_text())
    assert data["action"] == "pull" and data["repo"] == "sample"
    path = run("-c", "import request, inbox; assert request.ROOT == inbox.ROOT; print(request.SHARED)")
    assert path.endswith("-" + hashlib.sha256(str(root).encode()).hexdigest()[:16])
    print("PASS helpers use the chosen folder, pull tickets and workspace-specific temporary queue")

    other = home/"Elsewhere"
    other.mkdir()
    settings.write_text(json.dumps({"root": str(other), "additionalRoots": [str(repo)], "owners": []}))
    run("request.py","fetch",repo)
    queued = next((settings.parent/"queues").glob("*/*.json"))
    assert json.loads(queued.read_text())["repo"] == "."
    assert not (repo/"tmp").exists()
    settings.write_text(json.dumps({"root": str(other), "owners": []}))
    run("request.py","fetch",repo,success=False)
    settings.write_text(json.dumps({"root": str(root), "additionalRoots": [str(repo)], "owners": []}))
    run("request.py","fetch",repo,success=False)
    print("PASS direct repository queue outside checkout, excluded and overlapping folders rejected")

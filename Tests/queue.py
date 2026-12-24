"""Check publishing from a workspace without access to the main queue."""
import errno
import json
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path.cwd()))
import request

with tempfile.TemporaryDirectory(dir=Path(".build").resolve()) as t:
    root = Path(t)
    repo = root / 'proj'
    subprocess.run(['git', 'init', '-qb', 'main', repo], check=True)
    (repo / 'example').write_text('test')
    args = SimpleNamespace(repo=repo, action="commit", message="Preview", all=True,
                           paths=[], shared=False)
    primary = root / "normal"
    secondary = root / "second"
    publish = request.publish

    def simulated(folder, data):
        if folder == primary:
            raise PermissionError(errno.EPERM, "mock workspace denial")
        return publish(folder, data)

    with patch.object(request, "SHARED", secondary), patch.object(request, "QUEUE", primary), \
            patch.object(request, "publish", simulated):
        target = request.submit(args, root, primary)
        assert target.parent == secondary and json.loads(target.read_text())["repo"] == "proj"
        assert stat.S_IMODE(secondary.stat().st_mode) == 0o700
        args.shared = True
        other = request.submit(args, root, primary)
        assert target != other and other.parent == secondary
    for problem in ("other-access", "symlink"):
        if problem == "other-access":
            secondary.chmod(0o755)
        else:
            secondary.chmod(0o700)
            secondary.rename(root / "real")
            secondary.symlink_to(root / "real")
        try:
            publish(secondary, b"{}")
        except ValueError:
            pass
        else:
            raise AssertionError(problem)
    print("PASS fallback on write denial, explicit shared inbox, insecure mode and symlink rejection")

"""Isolated local Git remotes, no GitHub access."""
from pathlib import Path
import json
import os
import subprocess as sp
import tempfile
import uuid

binary = Path(".build/batch-check").resolve()
with tempfile.TemporaryDirectory(prefix="batch-test-",dir=Path(".build").resolve()) as t:
    root = Path(t)
    queue = root/"queue"
    queue.mkdir(mode=0o700)
    env = dict(os.environ, GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1", GIT_ALLOW_PROTOCOL="file")
    for name in ["one","two","three"]:
        repo = root/"repos"/"sample"/name
        repo.mkdir(parents=True)
        dest = str(repo)+".git"
        def git(*args):
            return sp.check_output(["git","-c","user.name=Test","-c","user.email=test@example.invalid",*args],cwd=repo,env=env).decode().strip()
        git("init","-q","-b","main")
        git("init","-q","--bare","-b","main",dest)
        git("commit","-qm","base","--allow-empty")
        git("remote","add","origin",dest)
        git("push","-q","origin","main")
        base=git("rev-parse","HEAD")
        (repo/"sample").write_text(name)
        git("add","sample")
        git("commit","-qm","local edit")
        if name == "one":
            hook = repo/".git/hooks/pre-push"
            hook.write_text("""#!/bin/sh
echo "Running 2 tests using 1 worker"
echo "  ✓  1 browser.spec.js:12:3 › draws the sky (2s)" >&2
# Wait for the UI harness to observe the first result before the push can finish.
for i in $(seq 1 100); do
  if test -f .git/observed; then
    echo "  ✓  2 browser.spec.js:20:3 › opens a tour (1s)"
    exit 0
  fi
  sleep 0.1
done
exit 1
""")
            hook.chmod(0o755)
            git("config","core.hooksPath",str(hook.parent))
        ticket=dict(repo="sample/"+name,branch="main",head=git("rev-parse","HEAD"),files=[],message="",
                    action="push-dry-run",guided=False,expectedTarget=dest,expectedBase=base)
        (queue/(str(uuid.uuid4())+".json")).write_text(json.dumps(ticket))
    import sys
    from types import SimpleNamespace
    sys.path.insert(0, str(Path.cwd()))
    import inbox
    inbox.ROOT = root/"repos"
    inbox.QUEUE = root/"reviews"
    for name in ["first", "primary"]:
        repo = inbox.ROOT/name
        repo.mkdir()
        git("init","-qb","main")
        git("config","user.name","Test")
        git("config","user.email","test@example.invalid")
        git("config","commit.gpgsign","false")
        git("config","core.hooksPath",str(root/"no-hooks"))
        git("commit","-qm","base","--allow-empty")
        git("switch","-qc","feature/navigation")
        (repo/"edit").write_text(name+" change")
        git("add","edit")
        git("commit","-qm","Add keyboard navigation")
    req = inbox.submit(SimpleNamespace(command="review",primary=repo,branch=None,
        include=[(inbox.ROOT/"first","feature/navigation")],thread="Calendar",title="Keyboard navigation",
        description="Support arrow keys",shared=False))
    inbox.QUEUE = root/"packaged"
    git("clone","--quiet","--no-local",str(repo),str(inbox.ROOT/"destination"))
    repo=inbox.ROOT/"destination"
    git("config","user.name","Test")
    git("config","user.email","test@example.invalid")
    git("config","core.hooksPath",str(root/"no-hooks"))
    git("switch","-q","main")
    git("clone","--quiet","--no-local",str(repo),str(root/"separate"))
    source=repo
    repo=root/"separate"
    (repo/"packaged").write_text("packaged text")
    git("add","packaged")
    git("commit","-qm","Add bundled edit")
    packed=inbox.submit(SimpleNamespace(command="review",primary=source,branch=None,from_clone=repo,
        include=[],thread="Calendar",title="Packaged change",description="Test import",shared=False))
    inbox.QUEUE = root/"matching"
    (source/"packaged").write_text("packaged text")
    match = inbox.submit(SimpleNamespace(command="review",primary=source,branch=None,from_clone=repo,
        include=[],thread="Calendar",title="Match edits",description="Test exact match",shared=False))
    repo=inbox.ROOT/"primary"
    for name in ["ahead","behind","incoming","diverged","dirty","pins","replaced","wrong-branch"]:
        repo=inbox.ROOT/name
        repo.mkdir()
        dest=str(repo)+".git"
        git("init","-qb","main")
        git("config","user.name","Test")
        git("config","user.email","test@example.invalid")
        git("config","commit.gpgsign","false")
        git("config","core.hooksPath",str(root/"no-hooks"))
        git("init","-q","--bare","-b","main",dest)
        git("commit","--allow-empty","-qm","base")
        git("remote","add","origin",dest)
        git("push","-q","origin","main")
        base=git("rev-parse","HEAD")
        if name in ("behind","incoming","diverged"):
            git("switch","-qc","other")
            (repo/"incoming").write_text("new")
            git("add","incoming")
            git("commit","-qm","incoming")
            git("push","-q","origin","HEAD:main")
            git("switch","-q","main")
        if name in ("ahead","diverged","dirty","pins","replaced"):
            (repo/"outgoing").write_text("edit")
            git("add","outgoing")
            if name=="pins":
                git("update-index","--add","--cacheinfo","160000,"+base+",module")
            git("commit","-qm","outgoing")
        if name=="dirty": (repo/"unsaved").write_text("keep")
        if name=="wrong-branch": git("switch","-qc","work")
    # Generate real helper requests from a separate home. Both roots contain "sample".
    home = root/"user"
    config = home/".config/git-inbox/settings.json"
    config.parent.mkdir(parents=True)
    roots = [root/"Team", root/"Personal"]
    config.write_text(json.dumps(dict(root=str(roots[0]),additionalRoots=[str(roots[1])],owners=[])))
    def helper(script, *args):
        return sp.check_output([sys.executable,"-B",Path.cwd()/script,*args], cwd=repo,
                               env=dict(env, HOME=str(home)), text=True)
    for parent in roots:
        repo=parent/"sample"
        repo.mkdir(parents=True)
        git("init","-qb","main")
        git("config","user.name","Test")
        git("config","user.email","test@example.invalid")
        git("config","commit.gpgsign","false")
        git("config","core.hooksPath",str(root/"no-hooks"))
        git("commit","--allow-empty","-qm","base")
        git("switch","-qc","work/demo")
        (repo/"change").write_text(parent.name)
        git("add","change")
        git("commit","-qm","change in "+parent.name)
        (repo/"draft").write_text(parent.name)
        helper("request.py","commit",".","draft","-m","Draft in "+parent.name)
        assert len(list((parent/"tmp/git-inbox").glob("*.json"))) == 1
        (repo/"draft").unlink()
    reply=helper("inbox.py","review",".","--include",roots[0]/"sample","work/demo",
                 "--thread","Example","--title","Multi-folder","-m","Both checkouts")
    review_id=reply.splitlines()[0].split()[-1]
    assert helper("inbox.py","status",review_id).strip()=="Pending"
    sp.run([binary],cwd=root,env=env,check=True)
    assert helper("inbox.py","status",review_id).startswith("Merged into main")
    for parent in roots:
        repo=parent/"sample"
        assert git("branch","--show-current")=="main"
        assert git("show","main:change")==parent.name
        assert not (repo/"draft").exists()
    print("PASS same-name checkouts in separate roots merge through one helper review")

    for name in ["ahead","behind","incoming","diverged","dirty","pins","replaced"]:
        repo=inbox.ROOT/name
        remote=git("ls-remote","origin","refs/heads/main").split()[0]
        assert (remote==git("rev-parse","HEAD")) == (name in ("ahead","behind","incoming"))
        if name=="dirty": assert (repo/"unsaved").read_text()=="keep"
    print("PASS independent local and remote revision checks")
    repo=inbox.ROOT/"primary"
    assert inbox.decision(match.stem,False).startswith("Merged into main")
    inbox.QUEUE = root/"packaged"
    assert inbox.decision(packed.stem,False).startswith("Saved local branch")
    inbox.QUEUE=root/"reviews"
    assert inbox.decision(req.stem,False).startswith("Merged into main")
    assert (repo/"HISTORY.md").read_text().count("Add keyboard navigation")==2
    for name in ["first", "primary"]:
        repo=inbox.ROOT/name
        assert git("branch","--show-current")=="main"
        assert not git("branch","--list","feature/navigation")
    print("PASS thread helper reads the app receipt and confirms local cleanup")

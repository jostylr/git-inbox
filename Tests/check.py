from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import sys
import os
import subprocess
import json

sys.path.insert(0, str(Path.cwd()))
from request import submit

os.environ.update(GIT_CONFIG_NOSYSTEM="1",GIT_CONFIG_GLOBAL="/dev/null")
with TemporaryDirectory(dir=Path(".build").resolve(),prefix="inbox-test-") as tmp:
    root = Path(tmp)
    repo = root / "example"
    repo.mkdir()
    os.environ['HOME'] = str(root)
    def git(*args):
        return subprocess.check_output(["/usr/bin/git", *args],cwd=repo).decode().strip()
    def proposal(*paths, push=False):
        args = SimpleNamespace(repo=repo, action="push" if push else "commit",
            all=not paths and not push, paths=list(paths), message=None if push else "Test proposal")
        return submit(args, root, root / "queue")
    def check(ticket, mode="review", expected=None):
        run = subprocess.run([".build/runner", root, ticket, mode],text=True,
                              capture_output=True,timeout=15)
        output = run.stdout+run.stderr
        assert run.returncode == (0 if expected is None else 1), output
        if expected:
            assert expected in output, output
        return output
    git("init","-qb","main")
    git("config","user.name","Inbox Test")
    git("config","user.email","test@example.invalid")
    git("config","commit.gpgSign","false")
    git("config","core.hooksPath","/dev/null")
    (repo/"one file").write_text("one\n")
    (repo/"other").write_text("exclude this one\n")
    ticket = proposal("one file")
    assert "+one" in check(ticket)
    assert not (repo/".git/index").exists()
    print("PASS first commit preview leaves the index absent")
    check(ticket,"commit")
    assert git("ls-tree","--name-only","HEAD")=="one file"
    assert git("status","--porcelain")=="?? other"
    check(ticket,"review","HEAD changed")
    print("PASS first commit, selected path with a space, unrelated file, stale request")
    (repo/"one file").write_text("second\n")
    ticket = proposal("one file")
    before = (repo/".git/index").read_bytes()
    check(ticket,"race","reviewed changes")
    assert (repo/".git/index").read_bytes()==before
    print("PASS changes after review")
    git("add","other")
    staged = (repo/".git/index").read_bytes()
    check(ticket,"review","partial changes")
    assert (repo/".git/index").read_bytes()==staged
    print("PASS unrelated staged changes rejected and preserved")
    git("restore","--staged","other")
    git("add","one file")
    (repo/"one file").write_text("partial edit\n")
    check(ticket,"review","partial changes")
    git("restore","--staged","one file")
    print("PASS partial staging rejected")
    (repo/"one file").unlink()
    (repo/"-new").write_text("new\n")
    (repo/"a*b").write_text("literal\n")
    (repo/"axb").write_text("different\n")
    check(proposal("one file","-new","a*b"),"commit")
    assert git("ls-tree","--name-only","HEAD").splitlines()==["-new","a*b"]
    print("PASS deletion, leading dash, literal wildcard")
    check(proposal(),"commit")
    assert not git("status","--porcelain")
    print("PASS all files request")
    valid=proposal(push=True)
    git("remote","add","origin","git@github.com:example-org/test-inbox.git")
    check(valid,"review","No cached")
    git("update-ref","refs/remotes/origin/main","HEAD~1")
    assert "git@github.com:example-org/test-inbox.git" in check(valid)
    dry=submit(SimpleNamespace(repo=repo,action="push",dry_run=True,all=False,paths=[],message=None),root,root / "queue")
    assert json.loads(dry.read_text())["action"] == "push-dry-run"
    assert "git@github.com:example-org/test-inbox.git" in check(dry)
    remote=root/"remote.git"
    git("clone","-q","--bare",str(repo),str(remote))
    git("remote","set-url","origin",str(remote))
    for rev,expected in (("HEAD~1","Would fast-forward"),("HEAD","Already up to date")):
        base=git("rev-parse",rev)
        git("--git-dir="+str(remote),"update-ref","refs/heads/main",base)
        refs=git("--git-dir="+str(remote),"show-ref")
        output=subprocess.check_output([".build/runner",root,dry,"dry-local",base],text=True,timeout=15)
        assert expected in output and "Remote unchanged" in output, output
        assert git("--git-dir="+str(remote),"show-ref")==refs
    git("remote","set-url","origin","git@github.com:example-org/test-inbox.git")
    print("PASS dry run against local bare remote, fast-forward and up-to-date, no refs changed")
    git("remote","set-url","--push","origin","git@github.com:elsewhere/repo.git")
    check(valid,"review","direct GitHub SSH")
    print("PASS push preview, missing tracking ref, third-party push URL blocked")
    for key, value in [("repo","../outside"),("repo","/absolute"),("branch","-bad"),("action","shell"),("files",["../bad"])]:
        data=json.loads(valid.read_bytes())
        data[key]=value
        bad=valid.with_name("ec70db85-d46f-4337-b60f-3d1810f5d78a.json")
        bad.write_text(json.dumps(data))
        check(bad,"review","Invalid" if key!="action" else "data")
    print("PASS malformed requests and path escapes")

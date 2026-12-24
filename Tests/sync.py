"""Exercise the production workflow against a local bare origin; never push."""
import json, os, subprocess, sys, tempfile, uuid
from pathlib import Path
from types import SimpleNamespace

sys.path.insert(0, str(Path.cwd()))
from request import submit

os.environ.update(GIT_CONFIG_NOSYSTEM="1",GIT_CONFIG_GLOBAL="/dev/null")
with tempfile.TemporaryDirectory(dir=Path(".build").resolve(),prefix="inbox-test-") as tmp:
    root=Path(tmp)
    repo=root/"checkout"
    remote=root/"remote.git"
    repo.mkdir()
    os.environ["HOME"]=str(root)
    def git(*args):
        return subprocess.check_output(["/usr/bin/git",*args],cwd=repo,text=True).strip()
    def put(name,text):
        (repo/name).write_text(text+"\n")
    def commit(name,text):
        put(name,text)
        git("add","--",name)
        git("commit","-qm",text)
        return git("rev-parse","HEAD")
    def ask(action="sync"):
        return submit(SimpleNamespace(repo=repo,action=action,paths=[],all=False,message=None),root,root/"queue")
    def run(ticket,expected=None,mode="workflow",expect_error=None):
        out=root/"next.json"
        assert not out.exists()
        p=subprocess.run([".build/runner",root,ticket,mode],capture_output=True,text=True,timeout=35)
        msg=p.stdout+p.stderr
        if expect_error:
            assert p.returncode != 0 and expect_error in msg, msg
            assert not out.exists()
            return
        assert not p.returncode, msg
        if expected:
            assert out.exists(), msg
            assert json.loads(out.read_text())["action"] == expected, out.read_text()
            new=root/(str(uuid.uuid4())+".json")
            out.rename(new)
            return new
        assert not out.exists(),msg
        return msg

    git("init","-qb","main")
    git("config","user.name","Git Inbox Test")
    git("config","user.email","test@example.invalid")
    git("config","core.hooksPath","/dev/null")
    git("config","commit.gpgSign","false")
    common=commit("book","base")
    git("switch","-qc","incoming")
    incoming=commit("config","remote settings")
    git("switch","-qc","conflicting",common)
    conflict=commit("book","remote edit")
    git("switch","-q","main")
    git("clone","-q","--bare",repo,remote)
    git("remote","add","origin",remote)
    def set_remote(sha):
        git("--git-dir="+str(remote),"update-ref","refs/heads/main",sha)
    def reset_demo():
        # Only the disposable fixture can reach this code.
        assert repo.parent.name.startswith("inbox-test-")
        git("switch","-q","main")
        git("reset","--hard",common)
        git("update-ref","refs/remotes/origin/main",common)
        set_remote(incoming)

    # Start without any remote-tracking branch.
    set_remote(incoming)
    assert "Fetched" in run(ask("fetch"))
    assert git("rev-parse","HEAD")==common and git("rev-parse","origin/main")==incoming
    assert not (repo/".git/FETCH_HEAD").exists()
    assert not git("for-each-ref","--format=%(refname)","refs/remotes/origin/incoming")
    print("PASS fetch updates only the requested tracking branch",flush=True)
    ff=run(ask(),"merge")
    put("untracked","preserve")
    assert "Keep untracked" in run(ff,mode="review")
    (repo/"untracked").unlink()
    run(ff)
    assert git("rev-parse","HEAD")==incoming
    assert (repo/"config").read_text()=="remote settings\n"
    assert "0 ahead, 0 behind" in run(ask())
    print("PASS clean fast-forward, dirty guard and up-to-date stop",flush=True)
    reset_demo()
    local=commit("book","local edit")
    merge=run(ask(),"merge")
    run(merge,mode="stale",expect_error="cached branch changed")
    assert git("rev-parse","HEAD")==local
    run(ask(),expect_error="non-fast-forward")
    git("update-ref","refs/remotes/origin/main",common)
    merge=run(ask(),"merge")
    test=run(merge,"push-dry-run")
    assert git("show","-s","--format=%P","HEAD")==local+" "+incoming
    assert (repo/"book").read_text()=="local edit\n"
    assert (repo/"config").read_text()=="remote settings\n"
    publish=run(test,"push")
    assert "local edit" in run(publish,mode="review")
    assert git("--git-dir="+str(remote),"rev-parse","main")==incoming
    print("PASS stale guard, local two-parent merge, dry run and separate push proposal",flush=True)
    reset_demo()
    local=commit("book","my local edit")
    set_remote(conflict)
    run(run(ask(),"merge"),expect_error="Conflicting changes")
    assert git("rev-parse","HEAD")==local and not (repo/".git/MERGE_HEAD").exists()
    assert not git("status","--porcelain")
    print("PASS merge conflicts never enter the checkout",flush=True)
    git("update-ref","refs/remotes/origin/main",common)
    set_remote(incoming)
    put("config","untracked file with same name as incoming")
    put("book","staged")
    git("add","book")
    put("book","uncommitted")
    put("unrelated","keep")
    files=[repo/s for s in ["book","config","unrelated",".git/index",".git/HEAD",".git/refs/heads/main"]]
    before=[p.read_bytes() for p in files]
    proposal=run(ask(),"merge")
    dry=run(proposal,"merged-dry-run")
    sha=json.loads(dry.read_text())["candidate"]
    assert git("show","-s","--format=%P",sha)==local+" "+incoming
    assert git("show",sha+":config")=="remote settings"
    assert git("show",sha+":book")=="my local edit"
    assert git("rev-parse","HEAD")==local and [p.read_bytes() for p in files]==before
    reused=run(run(ask(),"merge"),"merged-dry-run")
    assert json.loads(reused.read_text())["candidate"]==sha
    live=run(dry,"merged-push")
    assert "Prepared branch" in run(live,mode="review")
    assert git("--git-dir="+str(remote),"rev-parse","main")==incoming
    assert [p.read_bytes() for p in files]==before
    original=live.read_bytes()
    tampered=json.loads(original)
    tampered["candidate"]=local
    live.write_text(json.dumps(tampered))
    run(live,mode="review",expect_error="does not match")
    print("PASS isolated workflow preserves staged/unstaged/untracked work byte for byte, reuses the result, rejects substitution",flush=True)

    live.write_bytes(original)
    set_remote(conflict)
    run(live,mode="publish-fixture",expect_error="GitHub changed")
    assert git("--git-dir="+str(remote),"rev-parse","main")==conflict
    set_remote(incoming)
    assert "Pushed and verified" in run(live,mode="publish-fixture")
    assert git("--git-dir="+str(remote),"rev-parse","main")==sha
    assert git("rev-parse","origin/main")==sha
    assert [p.read_bytes() for p in files]==before
    assert not git("--git-dir="+str(remote),"for-each-ref","refs/heads/git-inbox/")
    print("PASS publication to a local bare fixture, changed remote guard, single ref and post-push verification",flush=True)

    # Reconcile the local branch after the isolated push, preserving both layers.
    blocked=run(ask(),"merge")
    run(blocked,expect_error="Untracked or ignored path")
    assert [p.read_bytes() for p in files]==before
    (repo/"config").rename(repo/"config.local")
    run(blocked)
    assert git("rev-parse","HEAD")==sha and git("show",":book")=="staged"
    assert (repo/"book").read_text()=="uncommitted\n"
    assert (repo/"config.local").read_text()=="untracked file with same name as incoming\n"
    print("PASS reconcile after publication, with untracked collision protection",flush=True)

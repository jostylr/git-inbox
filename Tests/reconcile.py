"""Fast-forward with dirty files. All work occurs inside a disposable fixture."""
from pathlib import Path
import tempfile,subprocess,os,sys,json
from types import SimpleNamespace
sys.path.insert(0,str(Path.cwd()))
from request import submit
with tempfile.TemporaryDirectory(dir=Path('.build').resolve(),prefix='inbox-test-') as t:
    root=Path(t)
    os.environ['HOME']=str(root)
    repo=root/'demo'
    repo.mkdir()
    def git(*a):return subprocess.check_output(['git','-C',repo,*a]).decode().strip()
    def write(name,data): (repo/name).write_text(data)
    def run(mode="workflow",error=None):
        ticket=submit(SimpleNamespace(repo=repo,action='merge',paths=[],message=None,all=False),root,root/'queue')
        p=subprocess.run(['.build/runner',root,ticket,mode],capture_output=True,text=True,timeout=55)
        msg=p.stdout+p.stderr
        assert p.returncode==(1 if error else 0),msg
        if error:assert error in msg,msg
        return msg
    git('init','-qb','main')
    git('config','user.name','Demo')
    git('config','user.email','demo@example.invalid')
    git('config','core.hooksPath','/dev/null')
    git('remote','add','origin',str(root/'remote.git'))
    base='A\nB\nC\nD\nE\nF\nG\nH\nI\nJ\nK\n'
    write('mix',base)
    write('same','old')
    write('binary','\0old')
    write('.gitignore','protected\n')
    git('add','.')
    git('commit','-qm','base')
    start=git('rev-parse','HEAD')
    git('switch','-qc','incoming')
    write('mix',base.replace('K','remote'))
    write('same','new')
    write('incoming','added')
    write('protected','from remote')
    git('add','-f','.')
    git('commit','-qm','remote')
    dest=git('rev-parse','HEAD')
    git('update-ref','refs/remotes/origin/main',dest)
    git('switch','-q','main')
    write('mix',base.replace('K','conflicts'))
    before=(repo/'.git/index').read_bytes()
    run(error='Conflicting unstaged edits')
    assert git('rev-parse','HEAD')==start and (repo/'.git/index').read_bytes()==before
    git('add','mix')
    run(error='Conflicting staged edits')
    print("PASS separate staged and unstaged conflict handling")
    staged=base.replace('A','staged')
    final=staged.replace('F','working')
    write('mix',staged)
    git('add','mix')
    write('mix',final)
    write('same','new')
    write('binary','\0local')
    write('loose','untracked')
    write('protected','ignored')
    run(error='Untracked or ignored path')
    assert (repo/'protected').read_text()=='ignored'
    (repo/'protected').unlink()
    (repo/'.git/index.lock').write_text('held')
    run(error='Finish the existing')
    (repo/'.git/index.lock').unlink()
    print("PASS ignored collisions and index locks")
    print(run())
    assert git('rev-parse','HEAD')==dest
    assert git('show',':mix')==staged.replace('K','remote').strip()
    assert (repo/'mix').read_text()==final.replace('K','remote')
    assert (repo/'loose').read_text()=='untracked'
    assert (repo/'binary').read_text()=='\0local'
    assert (repo/'incoming').read_text()=='added'
    assert not git('diff','HEAD','--','same')
    recovery=next((repo/'.git').glob('inbox-*'))
    assert (recovery/'original.index').exists()
    assert not (repo/'.git/index.lock').exists()
    print('PASS partial staging, identical overlap, binary changes and independent additions')

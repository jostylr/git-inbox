"""Branch review and thread-message fixtures, with no access to live queues."""
from pathlib import Path
from types import SimpleNamespace
import sys, tempfile, json, os, subprocess as sp
sys.path.insert(0,str(Path.cwd()))
import inbox
runner=Path('.build/review-runner').resolve()
with tempfile.TemporaryDirectory(dir=Path('.build').resolve(),prefix='reviews-') as d:
    root=Path(d)
    inbox.ROOT=root
    inbox.QUEUE=root/'queue'
    inbox.SHARED=root/'shared'
    def git(repo,*args):
        return sp.check_output(['git','-C',str(repo),*args],text=True).strip()
    def init(name):
        repo=root/name
        repo.mkdir(parents=True)
        git(repo,'init','-qb','main')
        git(repo,'config','user.name','Test')
        git(repo,'config','user.email','test@example.invalid')
        git(repo,'config','commit.gpgsign','false')
        git(repo,'config','core.hooksPath',str(root/'no-hooks'))
        write(repo,'base','base')
        return repo
    def write(repo,path,text):
        (repo/path).write_text(text)
        git(repo,'add',path)
        git(repo,'commit','-qm','Change '+path)
        return git(repo,'rev-parse','HEAD')
    def propose(primary,branch=None,include=[]):
        return inbox.submit(SimpleNamespace(command='review',primary=primary,branch=branch,include=include,thread='Calendar work',title='Calendar navigation',description='Keyboard support\n\nTests pass.',shared=False))
    def run(t,action,err=None):
        r=sp.run([runner,root,t,action],text=True,capture_output=True)
        if err: assert r.returncode and err.lower() in r.stdout.lower(),r
        else: assert not r.returncode,r
        return r.stdout
    for shared in (False,True):
        t=inbox.submit(SimpleNamespace(command='notify',thread='Calendar',message='Choose a format',shared=shared,kind='input'))
        assert inbox.decision(t.stem,False)=='Pending'
        if not shared:run(t,'ack')
        assert inbox.decision(t.stem,True)==('Resolved' if shared else 'Acknowledged')
    print('PASS private and shared notifications, acknowledgment and resolution',flush=True)
    a=init('app')
    original=write(a,'HISTORY.md','# Existing history\n')
    git(a,'switch','-qc','topic/feature')
    one=write(a,'first','first text')
    two=write(a,'second','second text')
    t=propose(a)
    out=run(t,'preview')
    assert one[:10] in out and two[:10] in out and '+second text' in out and 'COMMIT' in out
    assert git(a,'rev-parse','main')==original and git(a,'branch','--show-current')=='topic/feature'
    (a/'notes').write_text('untracked')
    run(t,'delete')
    assert git(a,'branch','--show-current')=='main' and git(a,'rev-parse','HEAD^2')==two
    assert not git(a,'branch','--list','topic/feature') and (a/'notes').read_text()=='untracked'
    history=(a/'HISTORY.md').read_text()
    assert history.startswith('# Existing history') and 'Calendar work' in history and 'Keyboard support' in history and one[:10]+'\u0060 Change first' in history
    assert json.loads(t.read_text())['date'] in history
    assert inbox.decision(t.stem,False).startswith('Merged')
    run(t,'delete','closed')
    print('PASS branch on checkout, history, commit diffs, cleanup, duplicate guard',flush=True)
    b=init('other')
    git(b,'switch','-qc','topic')
    old=write(b,'extra','value')
    t=propose(b)
    write(b,'extra','updated')
    run(t,'delete','changed')
    assert git(b,'rev-parse','main')!=old
    t=propose(b)
    run(t,'stale','changed')
    t=propose(b)
    (b/'extra').write_text('edited')
    run(t,'delete','tracked edits')
    assert (b/'extra').read_text()=='edited'
    print('PASS changed tip, changed proposal and dirty checkout rejected',flush=True)
    p=init('umbrella')
    c=init('umbrella/child')
    base=git(c,'rev-parse','HEAD')
    git(p,'update-index','--add','--cacheinfo','160000',base,'child')
    git(p,'commit','-qm','Pin child')
    git(c,'switch','-qc','child-work')
    head=write(c,'work','child work')
    git(c,'switch','-q','main')
    main=write(c,'separate','another change')
    x=init('partner')
    git(x,'switch','-qc','partner-work')
    write(x,'file','partner')
    t=propose(p,'main',[(c,'child-work'),(x,'partner-work')])
    (p/'HISTORY.md').write_text('private notes')
    run(t,'delete','HISTORY.md')
    assert git(c,'rev-parse','HEAD')==main and git(x,'branch','--show-current')=='partner-work'
    assert (p/'HISTORY.md').read_text()=='private notes'
    (p/'HISTORY.md').unlink()
    print('PASS untracked primary history blocks entire batch before any branch changes',flush=True)
    run(t,'delete')
    assert git(c,'rev-parse','HEAD^2')==head and git(c,'rev-parse','HEAD^')==main
    assert git(p,'rev-parse','HEAD:child')==git(c,'rev-parse','HEAD')
    assert not (c/'HISTORY.md').exists() and 'partner-work' in (p/'HISTORY.md').read_text()
    assert not git(x,'branch','--list','partner-work') and not git(c,'branch','--list','child-work')
    print('PASS grouped review, independent repo, diverged child and automatic umbrella pin',flush=True)
    git(c,'switch','-qc','conflict')
    write(c,'base','feature')
    git(c,'switch','-q','main')
    write(c,'base','other')
    git(p,'switch','-qc','parent')
    write(p,'new','parent')
    before=git(p,'rev-parse','main')
    t=propose(p,None,[(c,'conflict')])
    run(t,'delete','conflict')
    assert git(p,'rev-parse','main')==before and git(c,'branch','--list','conflict')
    t=propose(p)
    run(t,'keep')
    assert git(p,'branch','--list','parent')
    print('PASS group conflict blocks all merges and cleanup is optional')

    m=init('main-checkout')
    work=root/'parallel-checkout'
    git(m,'worktree','add','-qb','other-thread',str(work),'main')
    tip=write(work,'test','parallel work')
    (work/'test').write_text('additional uncommitted work')
    t=propose(m,'other-thread')
    out=run(t,'delete')
    assert 'Kept local branches' in out and git(m,'rev-parse','HEAD^2')==tip
    assert git(work,'branch','--show-current')=='other-thread'
    assert (work/'test').read_text()=='additional uncommitted work'
    print('PASS active worktree and unpublished edits preserved')

    def clone_repo(source):
        clone = root / (source.name + '-copy')
        git(root,'clone','-q','--no-local',str(source),str(clone))
        git(clone,'config','user.name','Test')
        git(clone,'config','user.email','test@example.invalid')
        git(clone,'config','commit.gpgsign','false')
        git(clone,'config','core.hooksPath',str(root/'no-hooks'))
        return clone

    def bundle_request(dest,clone=None,archive=None,include=None,shared=True):
        return inbox.submit(SimpleNamespace(command='review',primary=dest,branch=None,
            include=[],include_clone=include or [],from_clone=clone,bundle=archive,
            thread='Draft review',title='Edit chapter',description='Tighten the argument.',shared=shared))

    def missing(dest,tip):
        assert sp.run(['git','-C',dest,'cat-file','-e',tip],capture_output=True).returncode

    target=init('draft')
    original=git(target,'rev-parse','HEAD')
    copy=clone_repo(target)
    tip=write(copy,'chapter','revised draft')
    t=bundle_request(target,copy)
    write(copy,'other','later work')
    out=run(t,'preview')
    assert '+revised draft' in out and 'later work' not in out
    missing(target,tip)
    assert git(target,'rev-parse','HEAD')==original
    print('PASS isolated bundle preview with separate clone on main, no target objects or refs',flush=True)
    (target/'base').write_text('uncommitted original')
    git(target,'add','base')
    run(t,'delete','tracked edits')
    missing(target,tip)
    index=git(target,'write-tree')
    run(t,'save')
    saved='git-inbox/import-'+tip[:12]
    assert git(target,'rev-parse',saved)==tip and saved in inbox.decision(t.stem,False)
    assert git(target,'rev-parse','HEAD')==original and git(target,'write-tree')==index
    assert (target/'base').read_text()=='uncommitted original' and not (target/'HISTORY.md').exists()
    print('PASS save bundle as branch preserves dirty checkout, staged edits and main',flush=True)
    dest=init('book')
    clone=clone_repo(dest)
    git(clone,'switch','-qc','draft')
    h=write(clone,'readme','book text')
    before=write(dest,'intro','later local work')
    t=bundle_request(dest,clone)
    run(t,'delete')
    assert git(dest,'rev-parse','HEAD^2')==h and git(dest,'rev-parse','HEAD^')==before
    assert (dest/'intro').read_text()=='later local work' and 'draft (bundle)' in (dest/'HISTORY.md').read_text()
    assert not git(dest,'branch','--list','draft') and git(clone,'rev-parse','draft')==h
    print('PASS cloned branch merges with a newer main and leaves the clone alone',flush=True)
    dest=init('text')
    clone=clone_repo(dest)
    h=write(clone,'theorem','proof')
    archive=root/'review.bundle'
    git(clone,'bundle','create',str(archive),'HEAD','^origin/main')
    t=bundle_request(dest,archive=archive)
    archive.unlink()
    meta=json.loads(t.read_text())['members'][0]
    payload=Path(str(t)+'.'+meta['bundle']+'.bundle')
    original=payload.read_bytes()
    payload.write_bytes(original+b'!')
    run(t,'delete','Bundle changed')
    missing(dest,h)
    payload.write_bytes(original)
    run(t,'delete')
    assert git(dest,'rev-parse','HEAD^2')==h
    print('PASS existing HEAD bundle copied, tamper blocked, original bundle file unnecessary',flush=True)
    parent=init('collection')
    child=init('collection/section')
    git(parent,'update-index','--add','--cacheinfo','160000',git(child,'rev-parse','HEAD'),'section')
    git(parent,'commit','-qm','Pin section')
    clone=clone_repo(child)
    h=write(clone,'section','updated')
    t=bundle_request(parent,include=[(child,clone)])
    run(t,'keep')
    assert git(parent,'rev-parse','HEAD:section')==h and git(child,'rev-parse','HEAD')==h
    print('PASS grouped clone bundle and automatic submodule pointer',flush=True)

    dest=init('reconcile')
    write(dest,'.gitignore','*.pdf\n*.cache\n')
    base=write(dest,'old','old chapter')
    copy=clone_repo(dest)
    for folder in (copy,dest):
        (folder/'base').write_text('matching chapter')
        (folder/'old').unlink()
        (folder/'renamed').write_text('new chapter')
        (folder/'new.pdf').write_bytes(b'\0PDF')
    git(copy,'add','-f','base','old','renamed','new.pdf')
    git(copy,'commit','-qm','Rename and edit chapters')
    mid=git(copy,'rev-parse','HEAD')
    tip=write(copy,'base','later fixes')
    ticket=bundle_request(dest,copy)
    (dest/'build.cache').write_text('private cache')
    assert 'EXACT MATCH '+mid in run(ticket,'preview')
    run(ticket,'keep','tracked edits')
    missing(dest,tip)
    print('PASS review recognizes one exact intermediate tree and requires special approval',flush=True)

    def blocked():
        run(ticket,'reconcile','No exact match')
        assert git(dest,'rev-parse','HEAD')==base and not (dest/'HISTORY.md').exists()
        missing(dest,tip)

    (dest/'new.pdf').write_bytes(b'\0different')
    blocked()
    assert (dest/'new.pdf').read_bytes()==b'\0different'
    (dest/'new.pdf').write_bytes(b'\0PDF')
    (dest/'extra').write_text('not part of this review')
    blocked()
    (dest/'extra').unlink()
    (dest/'renamed').chmod(0o755)
    blocked()
    (dest/'renamed').chmod(0o644)
    (dest/'renamed').unlink()
    (dest/'renamed').symlink_to(copy/'renamed')
    blocked()
    (dest/'renamed').unlink()
    (dest/'renamed').write_text('new chapter')
    print('PASS refuses mismatched ignored files, extra files, mode changes and symlinks',flush=True)
    git(dest,'add','base')
    staged=git(dest,'write-tree')
    blocked()
    assert git(dest,'write-tree')==staged
    git(dest,'restore','--staged','base')
    run(ticket,'edit-after-preview','Review changed')
    assert (dest/'base').read_text()=='new local edit'
    (dest/'base').write_text('matching chapter')
    print('PASS staged edits and changes after preview stay untouched',flush=True)

    oldindex=(dest/'.git/index').read_bytes()
    ref_lock=dest/'.git/refs/heads/main.lock'
    ref_lock.touch()
    run(ticket,'reconcile','Recovery:')
    ref_lock.unlink()
    assert git(dest,'rev-parse','HEAD')==base and (dest/'base').read_text()=='matching chapter'
    assert not (dest/'HISTORY.md').exists() and not (dest/'.git/index.lock').exists()
    assert (dest/'.git/index').read_bytes()==oldindex
    print('PASS blocked main update restores matching tree and preserves index',flush=True)
    result=run(ticket,'reconcile')
    assert 'Reconciled '+mid[:10] in result
    assert git(dest,'rev-parse','HEAD^2')==tip
    assert git(dest,'diff','--name-only',tip,'HEAD')=='HISTORY.md'
    assert not git(dest,'status','--porcelain')
    assert (dest/'build.cache').read_text()=='private cache'
    backups=list((dest/'.git').glob('inbox-*'))
    assert len(backups)==2
    for backup in backups:
        assert (backup/'original.index').read_bytes()==oldindex
        assert git(dest,'rev-parse','refs/git-inbox/backups/'+backup.name)==mid
        assert (backup/'matching.patch').stat().st_size>0
    print('PASS later changes and history applied with recoverable original contents and staging',flush=True)

    # The calculator has a gitlink with a populated checkout and no .gitmodules.
    owner = init('calculator')
    child = init('calculator/vendor/analytic')
    pin = git(child, 'rev-parse', 'HEAD')
    git(owner, 'update-index', '--add', '--cacheinfo', '160000', pin, 'vendor/analytic')
    git(owner, 'commit', '-qm', 'Pin analytic')
    parent = git(owner, 'rev-parse', 'HEAD')
    source = clone_repo(owner)
    tip = write(source, 'base', 'calculator fix')
    request = bundle_request(owner, source)
    (owner/'base').write_text('calculator fix')
    assert 'EXACT MATCH '+tip+' 1' in run(request, 'preview')

    def refuses_pin(ticket):
        assert 'EXACT MATCH' not in run(ticket, 'preview')
        run(ticket, 'reconcile', 'No exact match')
        assert git(owner, 'rev-parse', 'HEAD') == parent
        assert (owner/'base').read_text() == 'calculator fix'

    (child/'extra').write_text('untracked')
    refuses_pin(request)
    (child/'extra').unlink()
    (child/'base').write_text('local edits')
    refuses_pin(request)
    git(child, 'add', 'base')
    refuses_pin(request)
    git(child, 'commit', '-qm', 'Different revision')
    other = git(child, 'rev-parse', 'HEAD')
    refuses_pin(request)
    git(child, 'switch', '-q', '--detach', pin)
    moved = root/'moved-child'
    child.rename(moved)
    refuses_pin(request)
    child.symlink_to(moved, target_is_directory=True)
    refuses_pin(request)
    child.unlink()
    moved.rename(child)
    print('PASS dirty, staged, mismatched, missing and symlinked nested checkouts block reconciliation', flush=True)

    git(source, 'update-index', '--cacheinfo', '160000', other, 'vendor/analytic')
    git(source, 'commit', '-qm', 'Change analytic pin')
    refuses_pin(bundle_request(owner, source))
    git(source, 'rm', '-q', '--cached', 'vendor/analytic')
    git(source, 'commit', '-qm', 'Remove analytic pin')
    refuses_pin(bundle_request(owner, source))
    before = (child/'.git/index').read_bytes()
    assert 'Reconciled '+tip[:10] in run(request, 'reconcile')
    assert git(owner, 'rev-parse', 'HEAD:vendor/analytic') == git(child, 'rev-parse', 'HEAD') == pin
    assert (child/'.git/index').read_bytes() == before
    assert git(owner, 'diff', '--name-only', tip, 'HEAD') == 'HISTORY.md'
    assert not git(owner, 'status', '--porcelain')
    print('PASS unchanged gitlink reconciles without rewriting child, changed or removed pin blocked')

    # Replace a real shared grouped bundle, then import it with the Swift review engine.
    dest = init('manual')
    child = init('diagrams')
    source = clone_repo(dest)
    component = clone_repo(child)
    write(source, 'draft', 'first')
    write(component, 'figure', 'first')
    previous = bundle_request(dest, source, include=[(child, component)])
    write(source, 'draft', 'final')
    write(component, 'figure', 'final')
    spec = SimpleNamespace(command='review', primary=dest, branch=None,
        include=[], include_clone=[(child,component)], from_clone=source, bundle=None,
        thread='Draft review', title='Replace draft', description='New copy',
        shared=False, supersede=previous.stem)
    updated = inbox.submit(spec)
    assert updated.parent == previous.parent == inbox.SHARED
    assert inbox.decision(previous.stem,False) == 'Superseded by '+updated.stem
    assert len(list(inbox.SHARED.glob(previous.name+'.*.bundle'))) == 2
    run(previous,'keep','closed')
    assert 'Replace draft' in run(updated,'preview')
    run(updated, 'keep')
    assert (dest/'draft').read_text() == (child/'figure').read_text() == 'final'
    receipt = inbox.decision(updated.stem,False)
    assert receipt.startswith('Merged into main')
    try:
        inbox.retract(updated.stem)
    except ValueError as error:
        assert 'already closed' in str(error)
    else:
        raise AssertionError('Merged request was retracted')
    assert inbox.decision(updated.stem,False) == receipt
    print('PASS shared grouped replacement keeps its queue and archives, only the new review merges')
    next_tip = write(source, 'draft', 'withdraw this')
    ticket = bundle_request(dest, source)
    inbox.retract(ticket.stem)
    run(ticket, 'keep', 'closed')
    assert (dest/'draft').read_text() == 'final'
    print('PASS retracted bundle stays closed to the Swift merge engine')

"""Run the review CLI with an isolated home, lock contention and failure injection."""
import fcntl
import json
import os
from pathlib import Path
import subprocess as sp
import sys
import tempfile
from unittest.mock import patch

here = Path.cwd()
sys.path.insert(0, str(here))
import inbox

with tempfile.TemporaryDirectory(dir=here/'.build', prefix='reviews-') as d:
    root = Path(d)
    home = root/'home'
    settings = home/'.config/git-inbox/settings.json'
    settings.parent.mkdir(parents=True)
    settings.write_text(json.dumps(dict(root=str(root), owners=[])))
    env = dict(os.environ, HOME=str(home), GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1')
    queue = root/'tmp/git-inbox'
    repo = root/'project'
    def git(path, *args):
        return sp.check_output(['git', '-C', path, *args], env=env, text=True).strip()
    def run(*args, fail=None):
        res = sp.run([sys.executable, '-B', 'inbox.py', *args], text=True, env=env, capture_output=True)
        assert res.returncode == (1 if fail else 0), res
        if fail:
            assert fail.lower() in res.stderr.lower(), res
        return res.stdout.strip()
    def key(output):
        return output.splitlines()[0].split()[1]
    def request(uid):
        return queue/(uid+'.inbox')
    def status(uid):
        return run('status', uid)
    other = root/'other'
    for target in repo, other:
        target.mkdir()
        git(target, 'init', '-qb', 'main')
        git(target, 'config', 'user.name', 'Test')
        git(target, 'config', 'user.email', 'test@example.invalid')
        git(target, 'commit', '-qm', 'base', '--allow-empty')
        git(target, 'switch', '-qc', 'work')
        git(target, 'commit', '-qm', 'change', '--allow-empty')
    original = git(repo, 'show-ref')
    opts = ['--thread', 'Worlds', '--title', 'Precision', '-m', 'Test changes']
    first = key(run('review', repo, *opts))
    note = key(run('notify', '--thread', 'Worlds', 'Choose a color'))
    run('retract', note, fail='resolve')
    run('supersede', note, repo, *opts, fail='resolve')
    run('retract', first, '--thread', 'Elsewhere', fail='thread')
    run('supersede', first, other, *opts, fail='primary')
    run('supersede', first, repo, *opts, '--thread', 'Elsewhere', fail='thread')
    run('supersede', first, repo, *opts, '--branch', 'missing', fail='git')
    with request(first).open() as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        run('retract', first, fail='busy')
        run('supersede', first, repo, *opts, fail='busy')
    assert status(first) == status(note) == 'Pending'
    assert len(list(queue.glob('*.inbox'))) == 2
    print('PASS failed replacements, wrong project, label, notice and busy review stay untouched')

    def submit(prior=None):
        args = type('Args', (), dict(command='review', primary=repo, branch=None, include=[],
            thread='Worlds', title='New', description='Revision', shared=False, supersede=prior))
        return inbox.submit(args)
    inbox.ROOT, inbox.QUEUE, inbox.SHARED = root, queue, root/'shared'
    before = set(queue.iterdir())
    with patch.object(inbox, 'close_review', side_effect=OSError('receipt failed')):
        try:
            submit(first)
        except OSError as exc:
            assert 'receipt failed' in str(exc)
        else:
            raise AssertionError('Expected receipt failure')
    assert set(queue.iterdir()) == before and status(first) == 'Pending'
    print('PASS failed receipt rolls back replacement')

    close = inbox.close_review
    def interrupted(*args):
        close(*args)
        raise OSError('cleanup failed')
    with patch.object(inbox, 'close_review', side_effect=interrupted):
        committed = submit(first).stem
    assert status(first) == 'Superseded by '+committed and status(committed) == 'Pending'
    print('PASS interruption after publishing the receipt preserves its replacement')

    first = committed
    second = key(run('supersede', first, repo, *opts))
    assert status(first) == 'Superseded by '+second and status(second) == 'Pending'
    assert json.loads(request(second).read_bytes())['supersedes'] == first
    third = key(run('review', repo, '--supersede', second, *opts))
    assert status(second) == 'Superseded by '+third and status(third) == 'Pending'
    assert run('retract', third, '--thread', 'Worlds', '--reason', 'Cancelled') == 'Retracted · Cancelled'
    assert status(third) == 'Retracted · Cancelled'
    for closed in first, second, third:
        run('retract', closed, fail='closed')
        run('supersede', closed, repo, *opts, fail='closed')
    assert git(repo, 'show-ref') == original
    print('PASS replacement chain, status, preserved branch tips and immutable receipts')

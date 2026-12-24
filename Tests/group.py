"""Check sequencing with isolated requests and no GitHub operations."""
import importlib.util
import json
from pathlib import Path
import sys
import tempfile
from unittest.mock import patch

sys.path.insert(0, str(Path.cwd()))
spec=importlib.util.spec_from_file_location("batch",Path("request-batch.py"))
batch=importlib.util.module_from_spec(spec)
spec.loader.exec_module(batch)
with tempfile.TemporaryDirectory(dir=Path(".build").resolve()) as t:
    batch.QUEUE=Path(t)
    def project(k,action="push-dry-run",guided=False):
        return dict(repo=k,head="a"*40,expectedBase="b"*40,expectedTarget="git@github.com:example-org/"+k+".git",
                    action=action,branch="main",guided=guided,message="",files=[])
    components=[project("demo/one"),project("demo/two")]
    umbrella=project("demo",guided=True)
    checked=[]
    def process(tickets):
        assert len(tickets)==2
        for path,ident,p in tickets:
            assert p["repo"]!="demo"
            if p["action"]=="push":
                assert "push-dry-run" in checked
                msg="Pushed and verified aaaaaaaaaa"
            else:
                msg="Dry run passed. Would fast-forward to aaaaaaaaaa. Remote unchanged at bbbbbbbbbb."
            r=path.with_suffix(".json.result")
            r.write_text(json.dumps(dict(id=ident,result=msg+" · "+p["repo"]+" / main")))
        original_wait(tickets)
        checked.append(tickets[0][2]["action"])
    original_wait=batch.wait
    with patch.object(batch,"prepare",return_value=(components,umbrella)), \
         patch.object(batch,"proposal",lambda repo,a,g:project(str(repo.relative_to(batch.ROOT)),a,g)), \
         patch.object(batch,"git",lambda repo,*args:"a"*40 if args[0]=="rev-parse" else project(str(repo.relative_to(batch.ROOT)))["expectedTarget"]), \
         patch.object(batch,"wait",process):
        batch.run(None,None)
    assert checked==["push-dry-run","push"]
    waiting=[json.loads(f.read_bytes()) for f in batch.QUEUE.glob("*.json") if not f.with_suffix(".json.result").exists()]
    assert waiting==[umbrella]
    print("PASS group staging and umbrella last")

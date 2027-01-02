#!/usr/bin/env python3
"""A stand-in for Claude Code with something to say, for test/phone/phone.py.

It calls the hooks Roost gave it, as test/fake_claude.py does, and answers a
prompt with the first of REPLIES whose word is in it. No model is called.
"""
import json
import re
import subprocess
import sys
import time
import uuid
from pathlib import Path

if sys.argv[1:] == ["--version"]:
    print("2.1.303 (Claude Code)")
    sys.exit()

settings = json.loads(Path(sys.argv[sys.argv.index("--settings") + 1]).read_text())
session = str(uuid.uuid4())
server = next((json.loads(arg[len("--mcp-config="):])["mcpServers"].get("roost")
               for arg in sys.argv if arg.startswith("--mcp-config=")), None)

REPLIES = {
    "chart": """\
## The chart is in

`ledger chart` now draws spending by category, **largest first**.

- Reads the same file as `ledger list`
- Leaves out categories under 1%, and says how many
- 14 tests pass, 3 of them new

```
Groceries  ██████████████ 412.10
Rent       ██████████ 300.00
Transport  ███ 88.40
```

One thing to decide: should refunds count against their category, or show apart?""",
    "import": """\
I found why the import drops rows: the bank writes `1.234,56`, and we read it as 1.234.

I fixed the parser and added a test with a real export. The docs still show the old format.""",
    "docs": "The docs now show both number formats, with an example of each.",
}
OFFER = ("Warn about duplicate imports",
         "Importing the same export twice counts every row twice.\n\n"
         "Keep each row's hash in the ledger, skip rows already there, and say how many were skipped.")


def event(name, **fields):
    payload = json.dumps(dict(hook_event_name=name, session_id=session, **fields))
    for matcher in settings["hooks"].get(name, []):
        for hook in matcher["hooks"]:
            subprocess.run(hook["command"], input=payload, text=True, shell=True, check=True, capture_output=True)


def offer(title, brief):
    """Offer a task through Roost's MCP server."""
    lines = [dict(id=1, method="initialize", params=dict(protocolVersion="2025-11-25", capabilities={})),
             dict(method="notifications/initialized"),
             dict(id=2, method="tools/call",
                  params=dict(name="propose_task", arguments=dict(title=title, brief=brief)))]
    subprocess.run([server["command"], *server["args"]], capture_output=True, text=True,
                   input="".join(json.dumps(dict(line, jsonrpc="2.0")) + "\n" for line in lines))


def prompts():
    if "--" in sys.argv[:-1]:
        yield sys.argv[sys.argv.index("--") + 1]
    for line in sys.stdin:
        yield re.sub(r"\x1b\[[0-9;<]*[A-Za-z~]", "", line).strip()


event("SessionStart")
print("DEMO READY", flush=True)
for prompt in prompts():
    event("UserPromptSubmit", prompt=prompt)
    said = next((reply for word, reply in REPLIES.items() if word in prompt.lower()), "Done: " + prompt)
    if "budget" in prompt.lower():
        # At work for as long as anyone looks.
        time.sleep(100000)
    if "release" in prompt.lower():
        event("PermissionRequest", tool_name="Bash", tool_input=dict(command="git push origin v1.2"))
        sys.stdin.readline()
        said = "Pushed the tag."
    if "chart" in prompt.lower():
        Path("chart.py").write_text('"""Draw spending by category."""\n' + "\n".join("# line %d" % n for n in range(40)) + "\n")
    if "import" in prompt.lower():
        offer(*OFFER)
    print(said, flush=True)
    event("Stop", last_assistant_message=said)

#!/usr/bin/env python3
"""Project-local agent config for tests/e2e.sh: e2e_config.py <opencode|claude-mcp|claude-agents> <workdir>"""
import json
import os
import sys

here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
what, work = sys.argv[1], sys.argv[2]
rules = open(os.path.join(here, "agents", "rules.md")).read()
desc = "Works in the user's editor through the pairup tools. Start it only as the pairup skills describe."
sock = os.environ["PAIRUP_SOCKET_DIR"]
cmd = os.path.join(here, "bin", "pairup")

if what == "opencode":
    os.makedirs(os.path.join(work, ".opencode", "agents"), exist_ok=True)
    with open(os.path.join(work, ".opencode", "agents", "pairup.md"), "w") as f:
        f.write("---\ndescription: %s\nmode: subagent\npermission:\n  edit: deny\n---\n\n%s" % (desc, rules))
    with open(os.path.join(work, "opencode.json"), "w") as f:
        json.dump({"$schema": "https://opencode.ai/config.json", "mcp": {"pairup": {
            "type": "local", "command": [cmd, "mcp"], "timeout": 86400000, "codemode": False,
            "environment": {"PAIRUP_SOCKET_DIR": sock}}}}, f)
elif what == "claude-mcp":
    print(json.dumps({"mcpServers": {"pairup": {"type": "stdio", "command": cmd, "args": ["mcp"],
                                                "timeout": 86400000, "env": {"PAIRUP_SOCKET_DIR": sock}}}}))
elif what == "claude-agents":
    names = [d["name"] for d in json.load(open(os.path.join(here, "share", "tools.json")))["editor"]]
    print(json.dumps({"pairup": {"description": desc, "prompt": rules,
                                 "tools": ["Bash", "Read", "Grep", "Glob"] + ["mcp__pairup__" + n for n in names]}}))

import json
import shlex
import subprocess
import sys
from pathlib import Path

CONTRACT = json.loads(Path(__file__).with_name("contract.json").read_text())

lines = []
for note, keys in CONTRACT.items():
    out = subprocess.run(["bw", "get", "item", note], text=True,
                         stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    if out.returncode:
        sys.exit(f"bw get item {note} failed")
    for field in json.loads(out.stdout).get("fields") or []:
        key, value = field.get("name") or "", field.get("value") or ""
        if key in keys and value.strip():
            lines.append(f"export {key}={shlex.quote(value)}")
print("\n".join(lines))

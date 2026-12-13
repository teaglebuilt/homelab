"""Bitwarden Password Manager provisioning adapter. Never evaluate note text."""
import ipaddress
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from uuid import UUID

CONTRACT = json.loads(Path(__file__).with_name("contract.json").read_text())
MANAGED = set().union(*CONTRACT.values())
COMMON = {"PROXMOX_USERNAME", "PROXMOX_PASSWORD", "PROXMOX_VE_INSECURE",
          "PROXMOX_NETWORK_GATEWAY", "GRAYLOG_IP"}
SCOPES = {}
for cluster, node, prefix in (("application", "ONE", "APP_"), ("mlops", "TWO", "MLOPS_")):
    keys = COMMON | {k for k in MANAGED if k.startswith((prefix, f"PROXMOX_NODE_{node}_"))}
    for action in ("provision", "destroy"):
        SCOPES[f"kubernetes:{action}-{cluster}"] = keys
BOTH = set().union(*SCOPES.values())
SCOPES["_destroy-kubernetes"] = BOTH
SCOPES["_deploy-kubernetes"] = BOTH | {k for k in MANAGED if k.startswith("CLOUDFLARE_")} | {"EMAIL"}


def parse(name, body):
    result = {}
    for i, line in enumerate(body.splitlines(), 1):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        key, sep, value = line.partition("=")
        if (not sep or key not in CONTRACT[name] or key in result
                or not value.strip() or "\x00" in value):
            raise SystemExit(f"{name} line {i}: unknown, duplicate or invalid assignment")
        if key.endswith(("_IP", "_GATEWAY")):
            try:
                ipaddress.IPv4Address(value)
            except ValueError:
                raise SystemExit(f"{name}: invalid IPv4 address for {key}") from None
        result[key] = value
    return result


def bw(env, *args):
    return subprocess.run(["bw", *args], env=env, check=True, text=True,
                          stdout=subprocess.PIPE).stdout.strip()


def read_notes(env, required):
    owned = not env.get("BW_SESSION")
    if owned:
        env["BW_SESSION"] = bw(env, "unlock", "--raw")
        if not env["BW_SESSION"]:
            raise SystemExit("Unable to unlock Bitwarden")
    try:
        bw(env, "sync")
        data = {}
        for name in CONTRACT:
            ref = env.get("BW_" + name.upper().replace("-", "_") + "_ID")
            if ref:
                UUID(ref)
            item = json.loads(bw(env, "get", "item", ref or name))
            if (item.get("type") != 2 or item.get("name") != name
                    or (ref and item.get("id") != ref)):
                raise SystemExit(f"Expected Secure Note {name}")
            data.update(parse(name, item.get("notes") or ""))
        missing = required - data.keys()
        if missing:
            raise SystemExit("Missing variables: " + ", ".join(sorted(missing)))
        return {k: data[k] for k in required}
    finally:
        if owned:
            bw(env, "lock")


def main(args):
    if args == ["inventory"]:
        for line in Path(".envrc").read_text().splitlines():
            match = re.match(r"^\s*(?:export\s+)?([A-Za-z_]\w*)=", line)
            if match:
                key = match[1]
                group = next((n for n, keys in CONTRACT.items() if key in keys), "review locally")
                print(group, key)
        return 0
    if args == ["check"]:
        target = None
    elif len(args) == 2 and args[0] == "run" and args[1] in SCOPES:
        target = args[1]
    else:
        raise SystemExit("Allowed targets: " + ", ".join(sorted(SCOPES)))
    env = {k: v for k, v in os.environ.items() if k not in MANAGED
           and not k.startswith(("PROXMOX_VE_", "TF_VAR_proxmox_", "BW_", "BWS_"))
           and k not in {"PROVISION_TARGET", "CLOUDFLARE_API_TOKEN", "BITWARDENCLI_APPDATA_DIR"}
           and not k.startswith("DIRENV_")}
    vault = dict(env)
    vault.update({k: v for k, v in os.environ.items() if k.startswith("BW_") or k == "BITWARDENCLI_APPDATA_DIR"})
    values = read_notes(vault, SCOPES[target] if target else SCOPES["_deploy-kubernetes"])
    if target:
        env.update(values)
        return subprocess.run(["task", target], env=env).returncode
    print("Bitwarden deployment inputs validated")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except (OSError, ValueError, subprocess.CalledProcessError):
        sys.exit("Provisioning failed. Check bw login, sync, item IDs and Task installation.")

#!/usr/bin/env bash
set -eu
cd "$(git rev-parse --show-toplevel)"
tracked=$(git ls-files -- .envrc '.envrc.*' homelab.env homelab.sops.env)
if [[ -n "$tracked" ]]; then
  printf 'Remove local provisioning files from the index:\n%s\n' "$tracked" >&2
  exit 1
fi

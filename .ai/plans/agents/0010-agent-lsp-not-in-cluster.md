# ADR-0010: agent-lsp runs locally over stdio; it is not deployed in-cluster

## Status
Accepted — local install is unblocked. In-cluster deployment is rejected for
`teaglebuilt/homelab` and deferred, with a named shape, for a real-code repo.

## Context
`agent-lsp` (`github.com/blackwell-systems/agent-lsp`, Go, MIT, v0.24.7 on
2026-11-28) is an MCP server that wraps real language servers and keeps the
workspace index warm across calls. It exposes 66 tools and 24 skills, the
skills conforming to the Agent Skills standard at `agentskills.io` and
discoverable over MCP as prompts (`prompts/list` / `prompts/get`), embedded in
the binary with no install step. stdio by default; MCP Streamable HTTP via
`--http --port 8080 --listen-addr 0.0.0.0` with bearer auth from
`AGENT_LSP_TOKEN`, plus an unauthenticated `/health`. Images at
`ghcr.io/blackwell-systems/agent-lsp` carry per-language tags, each shipping one
toolchain. No Helm chart exists.

The question was whether our kagent agents should use it. The motivating pain is
real: `AgentTemplate/medday-developer` has no `tools:` at all, works through
builtin `bash` + `load_skill`, and its system prompt is a list of workarounds
for exactly the problems agent-lsp addresses — "pnpm dev waiting until tool
timeout is NOT a passing test", "do not invent code paths".

Measured from the repo and the cluster on 2026-11-29:

* Tracked file mix: **495 `.yaml`, 255 `.md`, 54 `.tf`, 23 `.py`, 2 `.ts`,
  1 `.go`.** agent-lsp's value is the symbol graph (`blast_radius`,
  `find_callers`, `type_hierarchy`, `simulate_chain`). `yaml-language-server`
  provides JSON-schema validation, not a symbol graph, and Helm templates are
  not valid YAML before rendering. `terraform-ls` is supported but absent from
  the autodetect table, so it needs an explicit `terraform:terraform-ls` arg.
* `WorkerPool/kagent-default`: limits 6 CPU / 8Gi, `replicas: 1`.
  `rustfs.storageSize: 1Gi` is the snapshot store, not the memory cap.
* `mlops-work-00` is the single worker node, already at ~129% memory *limit*
  overcommit.
* No `factory-*` Agents exist; the software-factory chart has never been
  deployed.

Two structural facts decide the question:

* **agent-lsp has no git and no remote mode.** It requires the source tree on
  its own local filesystem — `start_lsp(root_dir=<absolute>)`, `file://` URIs.
  None of the 66 tools branch, commit or push, and there is no generic file-read
  tool to round-trip a diff back out.
* **The agent's filesystem and any agent-lsp pod's filesystem are disjoint.**
  Agent working copies live at `/data/workspace/<repo>` inside the gVisor
  Substrate sandbox, cloned by the agent itself and snapshotted to rustfs — not
  an RWX PVC a second pod can mount. `SandboxConfig/gvisor-default` offers no
  sidecar or volume injection surface.

## Decision Drivers
* **Must not** trade away the Substrate sandbox to gain a working typecheck
* **Must** be expressible as a v1alpha3 tool reference (ADR: RemoteMCPServer only)
* **Should** earn its keep on the file types this repo actually contains
* **Should not** add memory limits to an already-overcommitted single worker
* **Should not** place a credential equivalent to code execution in `ai`

## Considered Options
### Option 1: Local install over stdio, for Claude Code
- **Pros**: zero cluster change; immediate value on the Python that exists;
  nothing to operate or secure
- **Cons**: helps the operator, not the in-cluster agents
### Option 2: In-sandbox agent-lsp alongside the agent
- **Pros**: would share the agent's own working copy, which is the only copy
  that matters
- **Cons**: **not expressible.** v1alpha3 tool refs accept `RemoteMCPServer`
  only, and sandbox loopback is not an egress destination — Actor egress leaves
  through the atenet router. Cold indexing also exceeds the 30s bash timeout and
  the LSP cache would blow the 1Gi snapshot budget every turn boundary
### Option 3: Read-only HTTP Deployment scoped to one real-code repo
- **Pros**: gives architect/reviewer roles real symbol navigation on the base
  branch, replacing blind grep; a read-only mount makes "read-only" structural
  rather than aspirational
- **Cons**: stateful pod holding a cloned private repo plus a token; the clone
  is only as fresh as the last restart; cannot see anything the agent just
  edited, so the verification tools stay useless
### Option 4: Move the whole edit + build + test loop into the agent-lsp pod
- **Pros**: genuinely solves the real constraints — no 30s timeout, no Actor
  memory cap, no per-turn snapshot, so `run_build` and `run_tests` would work
- **Cons**: requires a push-capable PAT and a git sidecar in the pod, and moves
  LLM-directed `execute_command` / `run_build` / `run_tests` **out of gVisor**
  into an ordinary pod in `ai`

## Decision
**Option 1** now. **Option 2** is impossible. **Option 4** is rejected.
**Option 3** is rejected for this repo on merit and deferred for
`nextgensolutions-llc/medday`, consumed as a `RemoteMCPServer` by the
architect/reviewer roles and explicitly not part of the developer's edit loop.

## Rationale
The filesystem coupling is the whole decision. Because agent-lsp can only index
a tree it owns locally, every editing and verification tool — `apply_edit`,
`safe_apply_edit`, `replace_symbol_body`, `run_build`, `run_tests`,
`/lsp-verify`, `/lsp-fix-all` — would operate on the wrong copy of the code. So
the thing that looks like the payoff is the thing we cannot have, and what
remains is base-branch *understanding*. That is worth something on a real
codebase and nothing on 495 YAML files.

Option 4 is the technically interesting one and it is the one to refuse
hardest. Trading away the gVisor sandbox — the entire reason the Substrate
machinery exists — to get a working `turbo check-types` is the wrong trade for a
single-operator homelab.

## Consequences
### Positive
- No new stateful pod, token, or memory pressure on the single worker
- The operator gets symbol navigation today at zero infrastructure cost
- The sandbox boundary stays intact
### Negative
- The real pain is unaddressed: the 30s bash tool timeout and the weak
  in-sandbox verify loop are exactly as they were
- Agents keep using grep-shaped navigation, with the token and turn cost that
  implies
### Neutral
- Reversible. Nothing was built, so revisiting costs only the build.

## Implementation Notes
- Local: `brew install blackwell-systems/tap/agent-lsp`, then `agent-lsp doctor`
  and `agent-lsp init`. Scope to Python: `agent-lsp python:pyright-langserver,--stdio`.
  Upstream suggests an allow-rule for `mcp__agent-lsp__*` to avoid 66 approval
  prompts; that is a settings change, decide it separately.
- Three other GitHub repos share the name `agent-lsp`, and the bare npm package
  `agent-lsp` is an unrelated v0.0.1 placeholder. The real one is
  `@blackwell-systems/agent-lsp`. Verify `blackwell-systems` on every reference.
- Upstream is 7 months old, bus-factor 1, releasing every few days, with two
  open issues of the kind that matter: **#14**, the server exits on a malformed
  JSON-RPC frame; **#80**, `replace_symbol_body` swallowed an adjacent function
  while reporting `errors_after: 0` on pyright. Pin by digest and keep it off any
  ingress path.
- Upstream documents that empty query results mean indexing has not finished,
  **not** that there are no references. Any agent prompt must say so explicitly,
  or the failure mode is a confidently wrong deletion.
- If Option 3 is ever built: workspace mounted **read-only** so the write tools
  fail at the filesystem layer; `RemoteMCPServer` URL ends in `/`, not `/mcp`,
  unlike every other entry in `platform/ai/kubernetes/mcp/`; auth configured on
  **both** `headersFrom` and the `EgressPolicy` destination, with the port
  included in the egress origin, or the controller reports ACCEPTED while every
  agent turn 401s; clone via an initContainer reading the PAT from a
  `secretKeyRef`, never a kustomize `replacement` into a CR.
- Unverified: the architect report cited `config.runtimeDefaults` = 6Gi per
  Actor. There is no `config.ate.dev` CRD on the cluster and no `runtimeDefaults`
  in the repo. Treat the per-Actor memory default as unknown; only the 8Gi
  WorkerPool limit and the 1Gi snapshot store are confirmed.

## Related Decisions
- ADR-0006 (code execution boundary), ADR-0007 (tiered MCP via agentgateway)

# Agent catalog

Generated from the live cluster on 2027-01-01. Regenerate with:

```sh
kubectl get agent -n ai -o json > /tmp/a.json
kubectl get agenttemplate -n ai -o json > /tmp/t.json
python3 -I -c '
import json
ag=json.load(open("/tmp/a.json"))["items"]
tp={t["metadata"]["name"]:t for t in json.load(open("/tmp/t.json"))["items"]}
for a in sorted(ag,key=lambda x:x["metadata"]["name"]):
    s=a["spec"]; tn=s.get("template",{}).get("ref",{}).get("name","-")
    t=tp.get(tn,{}).get("spec",{})
    subs=[x["subAgent"]["name"] for x in t.get("tools",[]) if "subAgent" in x]
    ready=next((c["status"] for c in a.get("status",{}).get("conditions",[]) if c["type"]=="Ready"),"?")
    print(a["metadata"]["name"], tn, s.get("harnessRef",{}).get("name"),
          t.get("modelConfig",{}).get("name"), ready, ",".join(subs) or "-")
'
```

## The tier rule

Every template is one of two kinds. Respect this when choosing a target.

- **Coordinator** — paid model. Plans, decomposes, synthesizes, judges. Never
  bound as another agent's subagent.
- **Worker** — `llmd-vllm-config` (self-hosted vLLM, 12 GB 4070, ~32k context).
  One narrow job, no subagents, returns something cheap to verify.

Default to a worker. Invoking a coordinator spends real money, so say so and get
agreement first.

## Agents

| Agent | Model | Tier | Kind | Subagents | Ready |
| --- | --- | --- | --- | --- | --- |
| `solutions-architect` | `claude-opus-5-gateway` | paid | coordinator | `documentation` | yes |
| `innovation-agent` | `claude-haiku-5-5` (pending deploy) | paid | coordinator | `solution-decomposer`, `capability-router`, `domain-expert`, `outdoor-iot-systems-engineer` | **no** |
| `ai-architect` | `llmd-vllm-config` | local | coordinator | `documentation` | yes |
| `knowledge-agent` | `llmd-vllm-config` | local | coordinator | `documentation`, `knowledge-scout`, `video` | yes |
| `documentation-agent` | `llmd-vllm-config` | local | worker | — | yes |
| `knowledge-scout-agent` | `llmd-vllm-config` | local | worker | — | yes |
| `scraping-service-agent` | `llmd-vllm-config` | local | worker | — | yes |
| `feed-agent` | `llmd-vllm-config` | local | worker | — | yes |
| `video-agent` | `llmd-vllm-config` | local | worker | — | yes |
| `llmd-inference-agent` | `llmd-vllm-config` | local | worker | — | yes |
| `workflow-agent` | `llmd-vllm-config` | local | worker | — | **no** |

`documentation` is the only agent that may write the knowledge tree.

## Short forms accepted as the `$agent` argument

| Typed | Resolves to |
| --- | --- |
| `architect`, `solutions-architect` | `solutions-architect` (paid) |
| `scout`, `knowledge-scout`, `knowledge-scout-agent` | `knowledge-scout-agent` |
| `scraper`, `scraping`, `scraping-service-agent` | `scraping-service-agent` |
| `docs`, `documentation`, `documentation-agent` | `documentation-agent` |
| `feed`, `feeds` | `feed-agent` |
| `video` | `video-agent` |
| `innovation`, `invent` | `innovation-agent` (paid) |
| `sandbox` | not an agent; selects the sandbox path |

## Not Ready right now

- **`workflow-agent`** — `GoldenActorCrashed`: cannot pull
  `ghcr.io/teaglebuilt/agent-plugin-workflow-agent@sha256:5439de91…`. The plugin
  package is missing or not public. Retrying on a backoff; it will not recover on
  its own.
- **`innovation-agent`** — was `UnsupportedConfiguration` ("consecutive Shared
  AgentTemplate tools exceed the kagent runtime boundary") because it bound
  `solutions-architect`, which has its own subagent. Unbound in
  `platform/ai/kubernetes/agents/kustomization.yaml` (`externalExperts: []`);
  awaiting deploy.

## Delegation depth

kagent rejects a chain of two Shared AgentTemplate subagents. A coordinator may
bind workers only. Binding another coordinator blocks the Agent with
`Compatible=False`, and the parent never becomes Ready.

## Known defect

Some selected firecrawl tool names carry a doubled prefix
(`firecrawl_firecrawl_search`) while the server discovers `firecrawl_search`. On
the kagent harness partial selection is enforced, so those selections may resolve
to no tools. Verify before relying on firecrawl through an agent.

## Not in this cluster

Earlier revisions of this skill routed to `platform-engineer`, `cilium-agent`,
`gpu-agent`, `observability-agent`, `research-agent` and `gitops-agent`. None of
these exist. Do not route to them.

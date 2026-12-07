# 0001 — Agent evaluation and improvement loop for platform-agents

**Status:** Accepted (Option 1 now, Option 2 next)
**Date:** 2026-12-04
**Deciders:** dteagle
**Supersedes:** The "Decision" sections of `homelab/.ai/stories/agent-evaluations.md` and `homelab/.ai/stories/improvement-loop.md`, but only where they say where code lives and what orchestrates it. Their evaluation method still applies (agentevals, OTLP session export, fail-closed gates, independent verifiers, human promotion).
**Related:** `platform/infrastructure/docs/adr/0001-polyrepo-infrastructure-catalog.md`, `platform/infrastructure/docs/adr/0003-oci-charts-in-ghcr.md`, `platform/ai/factories/model/docs/adr/0001-dagster.md`, `platform/ai/factories/model/docs/adr/0005-rented-compute.md`, `homelab/.ai/stories/task-framework.md`

## Context

### What exists

The evaluation pipeline was built inside `teaglebuilt/homelab` and works there. Milestones M0 through M2 of the agent-evaluations story are done:

- `homelab/platform/ai/.taskfiles/evals/` contains a Taskfile plus `invoke.sh`, `export-trace.sh` and `assert-score.sh`. Together they run invoke (A2A JSON-RPC), then export (agentevals `GET /api/streaming/sessions/{id}/otlp`), then score (`agentevals run`), then assert (fail closed).
- agentevals `0.12.0` runs as a Helm release in namespace `ai` on `mlops` with a Postgres run-history backend (`homelab/platform/ai/kubernetes/overlays/mlops/kustomization.yaml`). The `otel-agent` collector dual-exports to it.
- The SRE suite has an SDK-based `safety` grader and pytest tests.

The improvement-loop story is still only a proposal. It describes five n8n workflows (capture, triage, propose, verify, observe) on top of a new `agent_learning` Postgres schema.

### What changed

Following infrastructure ADR 0001 (polyrepo), agent definitions are moving to `platform-agents` (`platform/ai/agents`). The move is half done:

| Finding | Evidence |
|---|---|
| Eval suites are duplicated byte for byte | `homelab/platform/ai/agents/sre-team/evals/` and `platform/ai/agents/agents/sre-agent/evals/` are identical, and so are the two copies of `tests/test_safety.py` |
| The harness can't run against the new repo | The Taskfile hardcodes `{{.ROOT_DIR}}/platform/ai/agents/{{.SUITE}}/evals`, which is a homelab path |
| Suites are incomplete | `architect/` and `research-agent/` have an `eval_config.yaml` (EXACT trajectory) but no `eval_set.json`. `innovation-agent/`, `software-engineer/` and `hustler/` have no evals at all |
| CI/CD is empty | `.github/workflows/ci.yaml` and `cd.yaml` are zero bytes |
| Raw traces could be committed | `.eval-runs/` is not in `platform-agents/.gitignore`. Only `.gitkeep` is committed so far |
| An empty package slot exists | `packages/valuator` ("shared valuation utilities") contains only `__version__` |
| Concurrent runs can mix up evidence | `evals:run` passes `RUN_DIR` between steps through `.eval-runs/last-run-dir`. The improvement-loop story itself calls this a concurrency bug (§12) |
| The pinned version is behind upstream | Chart and CLI are pinned at `0.12.0`. PyPI `agentevals-cli` is at `0.16.1` |
| agentevals has no auth on the LAN | `evals.teaglebuilt.tech` is internal-only: the route attaches to `homelab-internal-gateway`, only the UniFi ExternalDNS publishes it, and the Cloudflare tunnel doesn't route it. Anything on the LAN can still read sessions and traces, since agentevals has no built-in auth. That's acceptable for a homelab, but the route must never move to the external gateway or tunnel |

### Forces

1. **Evidence integrity.** Exact session correlation, fail-closed gates, and no self-reported success. Both stories treat this as the non-negotiable requirement.
2. **One operator.** Every added control plane is one more thing to patch, back up and debug at 2am.
3. **The loop logic must be testable and reviewable.** Capture, triage, compare and gate are where bugs turn into bad promotions. JSON n8n exports and bash+jq are hard to unit-test and hard to review in a diff.
4. **Evals are shared across factories.** `platform/ai/README.md` says the same suites gate model promotion, agent and prompt changes, and harness parity. Model Factory already chose Dagster (model ADR 0001), but Dagster isn't deployed yet (model ADR 0005).
5. **Capacity is scarce.** The Substrate worker pool fits one Actor per worker. The values file warns: "Fewer workers than concurrent turns fails ... no worker has room". There is one 12 GB GPU, and vLLM on it also serves chat. Eval fan-out must be bounded.
6. **Topology.** n8n runs on `application`. kagent, agentevals and Substrate run on `mlops`. Learning Postgres would be CNPG on `application`, reached across the mesh.

### Knowledge tree grounding

- `tree/infrastructure/kubernetes/ai/ai-agents/39-agent-harness-testing-benchmark.md`: test pyramid (component per PR, integration daily, E2E weekly), at least 3 runs per stochastic case, a saved baseline for every comparison, and red-team failures block release. This matches the stories' four test layers.
- `tree/infrastructure/kubernetes/ai/ai-agents/34-agent-harness-verification-quality.md` §1.2 and §4.1: validators split into factual, format, safety, completeness, consistency and executability. The judge model must differ from the generating model.
- `tree/infrastructure/kubernetes/ai/agent-runtime/08-durable-agent-execution-temporal.md`: workflow/activity split, signals for human-in-the-loop, and a production checklist that assumes HA Temporal (2 frontend, 2 history, 2 matching) on replicated Postgres.
- `tree/infrastructure/kubernetes/ai/agent-runtime/14-agent-evaluation-benchmarks.md` "Continuous Evaluation Pipeline": a CI-triggered eval suite with thresholds.
- **Not covered by the tree:** Argo Workflows/Events, Dagster, Hatchet, or n8n as an orchestrator for this kind of loop. The orchestrator comparison below is my own reasoning, not grounded in your notes. Consider adding a note on it.

## Considered

All four options keep the following:

- agentevals as the trace scorer
- `agentevals-evaluator-sdk` only for custom graders
- A2A over HTTP with no kagent CLI dependency
- Per-agent `evals/` folders next to each agent in `platform-agents`
- homelab owns the agentevals Helm release, the OTel collector and the database bootstrap (infrastructure ADR 0001: domain repos own *what* runs, infrastructure owns *where*)

The options differ on three questions:

1. Is there a package?
2. What executes runs on Kubernetes?
3. What orchestrates the improvement loop?

### 1. Option 1 — Original stories, relocated to platform/ai

Closest to home. Carry the two stories out as written, with the code moved from `homelab/platform/ai` into `platform-agents`. No package and no new infrastructure.

**Architecture**

```text
platform/ai/agents/                         # platform-agents repo
├── Taskfile.yml                            # includes .taskfiles/evals and .taskfiles/learning
├── .taskfiles/
│   ├── evals/                              # MOVED from homelab, paths parameterized
│   │   ├── Taskfile.yml                    # EVALS_DIR = agents/{{.AGENT}}/evals
│   │   ├── invoke.sh  export-trace.sh  assert-score.sh
│   │   └── emit-event.sh                   # NEW: HMAC-signed POST to the n8n capture webhook
│   └── learning/                           # ingest / triage / compare (story §12)
├── agents/<agent>/evals/{eval_set.json,eval_config.yaml,evaluators/}
├── agents/<agent>/tests/                   # grader unit tests
├── learning/{contracts,migrations,verifiers,policies,tests}/
└── pyproject.toml                          # + agentevals-cli, agentevals-evaluator-sdk (dev)

platform/automation/workflows/agent-learning/   # n8n exports: capture, triage, propose, verify, observe
homelab/platform/ai/                            # keeps Helm, OTel, DB setup; delete agents/*/evals after parity
```

How it runs:

- Runs start from a laptop or CI (`task evals:run`). Each run writes `.eval-runs/<id>/` and then calls `emit-event.sh`.
- n8n workflow A (capture) persists the run into `agent_learning`.
- Workflows B through E run triage, proposal, verification and observation, as story §§6–10 describe.
- For the verify step (baseline against candidate), n8n can't run `agentevals` itself. It dispatches a `platform-agents` GitHub Actions workflow on a runner that can reach `ai.homelab.internal`. That requires a self-hosted runner in the cluster, which the stories assume but don't provide.

**C4**

Code level. The Taskfile chain stays bash and jq. The one structural fix: `RUN_DIR` is created once and passed explicitly through every step, and `last-run-dir` is no longer used.

```mermaid
flowchart LR
    run["task evals:run<br/>AGENT SUITE CASE"] --> inv["invoke.sh<br/>A2A message/send<br/>creates RUN_DIR"]
    inv -->|"RUN_DIR (explicit)"| exp["export-trace.sh<br/>poll sessions, exact contextId<br/>GET /sessions/{id}/otlp"]
    exp -->|"trace.otlp.json"| sc["agentevals run<br/>eval_set.json + eval_config.yaml"]
    sc -. "type: code" .-> ev["evaluators/*.py<br/>evaluator SDK"]
    sc -->|"score.json"| as["assert-score.sh<br/>fail closed"]
    as --> em["emit-event.sh<br/>HMAC POST"]
```

**C3**

Component level, inside n8n. The proposal lifecycle (8 states in `agent_learning.proposals.state`) is a state machine split across five n8n workflows and a SQL column.

```mermaid
flowchart TB
    wh["Webhook node<br/>HMAC + replay check"] --> A["A: agent-learning-capture"]
    A --> B["B: agent-learning-triage"]
    B -->|"approved candidate"| C["C: agent-learning-propose"]
    C -->|"draft PR"| D["D: agent-learning-verify"]
    D -->|"workflow_dispatch"| gha["GitHub Actions<br/>task evals:all baseline+candidate"]
    D -->|"human approves, merge"| E["E: agent-learning-observe"]
    A & B & C & D & E --> pg[("agent_learning schema")]
```

**C2**

Container level. Every piece exists today except the self-hosted runner and the learning schema. Calls between n8n (`application`) and kagent/agentevals (`mlops`) cross the cluster mesh.

```mermaid
graph TB
    subgraph app["application cluster"]
        n8n["n8n<br/>workflows A-E"]
        lpg[("CNPG Postgres<br/>agent_learning")]
        s3[("SeaweedFS S3<br/>sanitized evidence")]
    end
    subgraph ml["mlops cluster"]
        kagent["kagent controller + Agents<br/>A2A"]
        otel["otel-agent collector"]
        ae["agentevals 0.12<br/>sessions + run history"]
        runner["GH Actions runner<br/>(NEW, self-hosted)"]
    end
    gh["GitHub<br/>platform-agents"]
    dev["Laptop<br/>task evals:run"]
    dev -->|"A2A"| kagent
    runner -->|"A2A"| kagent
    kagent -->|"OTLP"| otel -->|"OTLP"| ae
    dev & runner -->|"OTLP export"| ae
    dev & runner -->|"event"| n8n
    n8n --> lpg
    n8n --> s3
    n8n -->|"draft PR, dispatch"| gh
    gh --> runner
```

**C1**

Context level. The system is "platform-agents evaluation and improvement". It sits between the operator, the agents under test, and GitHub as the promotion authority.

```mermaid
graph TB
    op["Operator (dteagle)<br/>reviews, approves, merges"]
    sys["Agent eval and improvement system<br/>Taskfile + n8n + agent_learning"]
    agents["kagent Agents<br/>(system under test)"]
    gh["GitHub<br/>PRs, branch protection"]
    llm["ai-gateway / model providers"]
    op -->|"runs evals, triages"| sys
    sys -->|"invokes via A2A"| agents
    agents --> llm
    sys -->|"draft PRs, status"| gh
    op -->|"merge"| gh
    style sys fill:#438DD5,color:#fff
```

### Option 2 — Kubernetes-native: `valuator` package and Argo Workflows/Events

The shiniest option. It answers both questions the brief raised for this option: yes to a package, and yes to a different execution layer on Kubernetes.

**Architecture**

**Package.** Turn the empty `packages/valuator` into the eval harness library and CLI. It doesn't replace agentevals; it wraps everything agentevals deliberately leaves out:

| Module | Responsibility |
|---|---|
| `valuator.a2a` | Send an A2A message and poll until the task reaches a terminal state (`completed`, `failed`, `canceled`, `input-required` treated as a failure) |
| `valuator.sessions` | Exact `contextId` to agentevals session correlation, wait for `isComplete`, OTLP export, content validation |
| `valuator.scoring` | Run `agentevals run` from the suite directory. Parse `score.json` into typed results |
| `valuator.gates` | Promotion policy: fail on missing telemetry, errors, mandatory safety metrics. Paired baseline/candidate comparison over N trials |
| `valuator.verifiers` | `Verifier` protocol plus built-ins: n8n disposable-workflow check, pytest-on-branch, read-only k8s assertions |
| `valuator.records` | Pydantic event and run-record contract (story §4), JSON Schema export, idempotent emit |
| `valuator.redact` | Sanitize OTLP before it leaves the run folder (secrets, MCP arguments) |
| `valuator.cli` | `valuator run / export / score / assert / compare / record` |

The Taskfile becomes a thin `uv run valuator ...` wrapper. This partly reverses the stories' "do not build `kagent_client.py`" rule, so here is why. That rule was about not depending on a version-skewed kagent CLI, and this package still uses raw A2A HTTP. What changed is the number of callers (laptop, CI, an orchestrator, and later Model Factory) and the logic each one needs: polling, correlation, redaction, records and trial statistics. Copying that bash four times would be the larger risk.

**Execution.** Argo Workflows runs evaluations, and Argo Events triggers them.

- `WorkflowTemplate/agent-eval-case`: one pod per step from `ghcr.io/teaglebuilt/valuator` (invoke, export, score, verify, record). Artifacts go to SeaweedFS S3.
- `WorkflowTemplate/agent-eval-suite`: `withParam` fan-out over `eval_id × trials`. A `synchronization.semaphore` caps concurrency at the Substrate worker count.
- `WorkflowTemplate/agent-candidate-compare`:
  1. `helm install` the candidate chart from the PR's OCI tag into an `ai-eval` namespace as `<agent>-cand-<sha>`.
  2. Run the suite against the baseline and the candidate.
  3. Post a GitHub commit status.
  4. Uninstall the candidate.
- `CronWorkflow/nightly-evals`: off-hours, so it doesn't compete with chat for vLLM.
- Argo Events `EventSource`s: GitHub webhook (`pull_request` on `platform-agents`, label `eval:run`), calendar, and a generic webhook. `Sensor`s submit the templates above.
- n8n leaves the critical path. It only receives notifications and hosts a human triage form.
- agentevals is upgraded to 0.16.x after re-checking the session-export and run-history contracts.

**C4**

Code level: the `valuator` package.

```mermaid
classDiagram
    class A2AClient { +send(agent, prompt) Task +await_terminal(task_id, timeout) Task }
    class SessionExporter { +find_exact(context_id) Session +await_complete() +export_otlp(run_dir) Path }
    class Scorer { +score(trace, suite_dir) ScoreReport }
    class Gate { +evaluate(ScoreReport, Policy) GateResult }
    class Comparator { +paired(baseline[], candidate[], Policy) Verdict }
    class Verifier { <<protocol>> +verify(RunContext) Outcome }
    class RunRecord { run_id task_id context_id trace_id agent_revision eval_set_sha256 verdict }
    class Redactor { +sanitize(otlp) otlp }
    A2AClient --> SessionExporter
    SessionExporter --> Redactor
    Redactor --> Scorer
    Scorer --> Gate
    Gate --> RunRecord
    Verifier --> RunRecord
    Comparator --> Gate
```

**C3**

Component level, inside the Argo control plane. Sensors map events to templates. The semaphore ConfigMap is the capacity guard.

```mermaid
flowchart LR
    subgraph events["Argo Events"]
        es1["EventSource: github"]
        es2["EventSource: calendar"]
        es3["EventSource: webhook"]
        bus["EventBus (JetStream)"]
        sn["Sensors"]
    end
    subgraph wf["Argo Workflows"]
        t1["agent-eval-case"]
        t2["agent-eval-suite"]
        t3["agent-candidate-compare"]
        sem[("semaphore<br/>= substrate workers")]
    end
    es1 & es2 & es3 --> bus --> sn
    sn --> t2 & t3
    t2 --> t1
    t3 --> t2
    t1 -. acquire .-> sem
```

**C2**

Container level. New: Argo Workflows controller, Argo Events with EventBus, the `valuator` image, and the ephemeral `ai-eval` namespace.

```mermaid
graph TB
    subgraph ml["mlops cluster"]
        aw["Argo Workflows controller"]
        aev["Argo Events + EventBus"]
        pods["valuator step pods"]
        cand["ai-eval ns<br/>candidate Agent release"]
        kagent["kagent + baseline Agents"]
        ae["agentevals 0.16<br/>Postgres history"]
        otel["otel-agent collector"]
    end
    subgraph app["application cluster"]
        lpg[("agent_learning")]
        s3[("SeaweedFS S3")]
        n8n["n8n<br/>notify + triage form"]
    end
    gh["GitHub"]
    gh -->|"webhook"| aev --> aw --> pods
    pods -->|"A2A"| kagent & cand
    kagent & cand -->|"OTLP"| otel --> ae
    pods -->|"export/score"| ae
    pods --> lpg & s3
    pods -->|"commit status"| gh
    pods -->|"notify"| n8n
```

**C1**

Context level. Same actors as Option 1. GitHub events now drive the system directly instead of a person running Taskfile.

```mermaid
graph TB
    op["Operator"]
    sys["Agent eval system<br/>valuator + Argo"]
    agents["kagent Agents (baseline + candidate)"]
    gh["GitHub"]
    llm["ai-gateway / providers"]
    gh -->|"PR events"| sys
    sys -->|"A2A"| agents --> llm
    sys -->|"status checks"| gh
    op -->|"review, merge"| gh
    sys -->|"notifications"| op
    style sys fill:#438DD5,color:#fff
```

### Option 3 — Long term: Temporal replaces n8n as the agent-task control plane

If I designed this without regard to what exists: the improvement-loop story's proposal table, idempotency table, retry rules, DLQ and pause switch amount to hand-building durable execution on n8n and SQL. Option 3 replaces n8n with an engine built for that job. It also answers the open "Agent Task Management" roadmap item (`task-framework.md`: "every agent execution produces a learning record"), because every agent task becomes a workflow, and evals and improvements become workflows over those tasks.

**Architecture**

- Temporal server on `mlops`, backed by CNPG Postgres. This is a single-replica-per-service homelab profile, a deliberate departure from the tree's HA checklist (`08-durable-agent-execution-temporal.md`, Deployment Checklist).
- Python workers in `platform-agents`. Activities are `valuator` functions (same package as Option 2).
- `AgentTaskWorkflow`: wraps every A2A execution from any front door. It records IDs, waits for a terminal state, exports the trace, and runs the verifier.
- `EvaluationWorkflow`: suite fan-out as child workflows. A worker-slot limit on the `evals` task queue caps concurrency.
- `ImprovementWorkflow`, one per proposal:
  1. Triage, then propose by invoking the improvement-author agent.
  2. Wait for signals: `pr_opened`, `pr_review`, `merged`, `deployed`.
  3. Run a durable timer for the observation window.
  4. Roll back on regression.
- Human approval stays in GitHub. A small webhook bridge turns GitHub events into Temporal signals.
- n8n becomes one of several front doors (with OpenWebUI and Claude Code). A thin Task API submits `AgentTaskWorkflow`s.
- `agent_learning` Postgres stays as the reporting store. Temporal history isn't a query store, so workflows write records through activities.

**C4**

Code level: workflow and activity shape.

```mermaid
classDiagram
    class ImprovementWorkflow {
      +run(proposal_id)
      +signal pr_opened(url)
      +signal pr_review(state)
      +signal deployed(digest)
      +query status()
    }
    class EvaluationWorkflow { +run(agent, revision, suite, trials) Verdict }
    class AgentTaskWorkflow { +run(agent, prompt, source) RunRecord }
    class Activities {
      +a2a_send() +await_terminal()
      +export_session() +score()
      +verify() +write_record()
      +open_draft_pr() +helm_candidate()
    }
    ImprovementWorkflow --> EvaluationWorkflow : child
    EvaluationWorkflow --> AgentTaskWorkflow : child per case x trial
    AgentTaskWorkflow --> Activities
    ImprovementWorkflow --> Activities
```

**C3**

Component level, inside the worker deployment. Task queues separate capacity classes.

```mermaid
flowchart LR
    subgraph worker["platform-agents worker"]
        q1["queue: agent-tasks<br/>max = substrate workers"]
        q2["queue: evals"]
        q3["queue: learning"]
        wf["workflow defs"]
        act["activities (valuator)"]
    end
    api["Task API"] --> q1
    bridge["GitHub signal bridge"] --> q3
    q1 & q2 & q3 --> wf --> act
```

**C2**

Container level.

```mermaid
graph TB
    subgraph ml["mlops cluster"]
        ts["Temporal server<br/>frontend/history/matching"]
        tpg[("CNPG Postgres<br/>temporal")]
        w["platform-agents workers"]
        api["Task API + GitHub bridge"]
        kagent["kagent Agents"]
        ae["agentevals"]
    end
    subgraph app["application cluster"]
        lpg[("agent_learning")]
        s3[("SeaweedFS S3")]
        n8n["n8n (front door)"]
    end
    owui["OpenWebUI"]
    cc["Claude Code"]
    gh["GitHub"]
    owui & cc & n8n --> api --> ts --> tpg
    w <-->|"poll task queues"| ts
    w -->|"A2A"| kagent
    w --> ae & lpg & s3
    gh -->|"webhooks"| api
    w -->|"PRs, status"| gh
```

**C1**

Context level. The system becomes the agent task platform, and evaluation is one of its uses.

```mermaid
graph TB
    users["Front doors<br/>OpenWebUI, Claude Code, n8n"]
    op["Operator"]
    sys["Agent task platform<br/>Temporal + valuator"]
    agents["kagent Agents"]
    gh["GitHub"]
    users -->|"submit tasks"| sys
    sys -->|"A2A"| agents
    sys <-->|"PRs, signals"| gh
    op -->|"approve, merge"| gh
    style sys fill:#438DD5,color:#fff
```

### Option 4 — `valuator` package and Dagster shared with Model Factory (recommended)

Why this is the fourth option: Options 2 and 3 each add a control plane (Argo Workflows plus Argo Events, or Temporal) that only agent evals would use. You have already committed to Dagster as the AI-platform orchestrator (model ADR 0001), and `platform/ai/README.md` says one set of eval suites gates both model and agent promotion. Running agent evals on that same Dagster gives you one orchestrator and one lineage graph ("which eval run justified which promotion") across both factories. The `valuator` package from Option 2 holds the logic. n8n stays, but only as a front door.

**Architecture**

- **`valuator` package**, same modules as Option 2. Every orchestrator calls it, and orchestrators hold no scoring or gating logic. That keeps the orchestrator replaceable (see fitness functions).
- **Dagster code location `agent_evals`** in `platform-agents/orchestration/`, published as an image. It runs on the shared Dagster instance that homelab deploys on `mlops`, next to Model Factory's code location.
  - Assets, keyed by dynamic partitions of `agent × revision`:
    - `eval_trace`: one exported OTLP file per case and trial, in S3
    - `eval_score`: typed `score.json`
    - `verified_outcome`: verifier evidence
    - `run_record`: a row in `agent_learning`
  - Asset checks act as gates: `telemetry_complete`, `safety_zero_violations`, `no_unknown_outcomes`. Promotion requires them all to pass.
  - Jobs:
    - `suite_run`
    - `candidate_compare`: deploy the candidate into `ai-eval`, run paired trials, post a GitHub status, tear down
    - `propose`: invoke the improvement-author agent, open a draft PR
    - `observe`
  - Sensors:
    - `github_pr_sensor` on `platform-agents` PRs: labels and synchronize events
    - `argocd_sync_sensor`, which detects that the deployed agent digest changed and triggers `observe`
    - `capture_sensor`, which picks up completion events from the Task API or webhook
  - Schedule: `nightly_suites` (off-hours)
- **Execution:** `K8sRunLauncher` runs each run in a Job. A Dagster run-queue tag concurrency limit (`agent: N` set to the Substrate worker count) protects capacity.
- **n8n** keeps human-facing glue: Slack/Telegram notifications, the triage form for `unknown` outcomes, and forwarding OpenWebUI thumbs and other webhooks to Dagster's GraphQL `launchRun`.
- **Human approval** is the GitHub PR review, and branch protection enforces it. Dagster waits by observing GitHub state through a sensor, not by holding a long-lived run open.

**C4**

Code level: the Dagster definitions in the `agent_evals` code location.

```mermaid
flowchart TB
    subgraph defs["orchestration/agent_evals/definitions.py"]
        p["DynamicPartitions<br/>agent x revision"]
        a1["asset eval_trace"] --> a2["asset eval_score"] --> a4["asset run_record"]
        a3["asset verified_outcome"] --> a4
        c1{{"check telemetry_complete"}} -.-> a1
        c2{{"check safety_zero_violations"}} -.-> a2
        c3{{"check no_unknown_outcomes"}} -.-> a3
        j1["job suite_run"]
        j2["job candidate_compare"]
        j3["job propose"]
        j4["job observe"]
        s1(["sensor github_pr"]) --> j2
        s2(["sensor argocd_sync"]) --> j4
        s3(["schedule nightly"]) --> j1
    end
    lib["valuator (package)"]
    a1 & a2 & a3 & j2 & j3 --> lib
```

**C3**

Component level, inside the shared Dagster deployment: two code locations, one instance, one run queue.

```mermaid
flowchart LR
    subgraph dag["Dagster (mlops)"]
        web["webserver + GraphQL"]
        dmn["daemon<br/>sensors, schedules, run queue"]
        cl1["code location<br/>model_factory"]
        cl2["code location<br/>agent_evals"]
        rl["K8sRunLauncher"]
        meta[("Dagster Postgres")]
    end
    n8n["n8n"] -->|"launchRun"| web
    dmn --> cl1 & cl2
    dmn --> rl
    web & dmn --> meta
```

**C2**

Container level. The only new infrastructure is Dagster, which Model Factory already plans to deploy (model ADR 0005: "deploy it to mlops once a run succeeds end to end").

```mermaid
graph TB
    subgraph ml["mlops cluster"]
        dag["Dagster<br/>webserver, daemon"]
        runs["run Jobs<br/>valuator image"]
        cand["ai-eval ns<br/>candidate Agent"]
        kagent["kagent + Agents"]
        otel["otel-agent"]
        ae["agentevals"]
    end
    subgraph app["application cluster"]
        lpg[("agent_learning")]
        s3[("SeaweedFS S3")]
        n8n["n8n<br/>notify, triage form"]
    end
    gh["GitHub"]
    argo["ArgoCD"]
    gh -. "polled by sensor" .-> dag
    argo -. "polled by sensor" .-> dag
    n8n -->|"launchRun"| dag
    dag --> runs
    runs -->|"A2A"| kagent & cand
    kagent & cand --> otel --> ae
    runs --> ae & lpg & s3
    runs -->|"draft PR, status"| gh
    runs -->|"notify"| n8n
```

**C1**

Context level. One evaluation and promotion system serves both factories.

```mermaid
graph TB
    op["Operator"]
    sys["AI platform eval and promotion<br/>Dagster + valuator"]
    agents["kagent Agents"]
    models["Model Factory releases"]
    gh["GitHub"]
    fd["Front doors<br/>n8n, OpenWebUI"]
    fd -->|"feedback, triggers"| sys
    sys -->|"A2A evals"| agents
    sys -->|"model evals"| models
    sys <-->|"PRs, status"| gh
    op -->|"approve, merge"| gh
    style sys fill:#438DD5,color:#fff
```

### Comparison

Scores run 1 to 5, higher is better. The weights reflect the forces above.

| Attribute (weight) | 1 Relocate | 2 Argo + valuator | 3 Temporal | 4 Dagster + valuator |
|---|---|---|---|---|
| Evidence integrity (25%) | 3: bash+jq, JSON workflows | 5 | 5 | 5 |
| One-operator operability (25%) | 4: nothing new except a runner | 2: Workflows + Events + JetStream | 2: Temporal + DB, a new paradigm | 3: one planned platform shared with Model Factory |
| Testability and reviewability of loop logic (20%) | 2 | 4 | 5: time-skipping workflow tests | 4 |
| Reuse across factories (15%) | 2 | 3 | 4 | 5 |
| Time to first value (15%) | 5 | 3 | 2 | 3 |
| **Weighted** | **3.20** | **3.45** | **3.65** | **4.00** |

Reasonable people could disagree on operability. If you count Dagster as a 4 because Model Factory will run it anyway, Option 4 widens its lead. If Model Factory abandons Dagster, Option 4 drops to about Option 3's score, and Temporal becomes the better long-term bet because it also solves task management.

## Decision

**Adopt Option 1 now, then move to Option 2.** (Decided 2026-12-04 by dteagle. Option 4 was the original recommendation; its reasoning stays below for reference.)

- **Now (Option 1):** relocate the Taskfile harness into `platform-agents` (`.taskfiles/evals/`), parameterize paths, pass `RUN_DIR` explicitly, then build improvement-loop capture with n8n and `agent_learning`.
- **Next (Option 2):** move the harness logic into `packages/valuator` and run it with Argo Workflows/Events. Keep the Option 1 Taskfile working as a thin wrapper over `valuator` so the switch is not a rewrite.

### Original recommendation (superseded)

**Adopt Option 4, delivered in order so each step is useful on its own.**

1. **Now, no new infrastructure.** Make `platform-agents` the single source of truth.
   - Move the Taskfile harness over.
   - Delete the homelab `agents/*/evals` copies once both repos give the same results.
   - Build `valuator` (a2a, sessions, scoring, gates, records, redact, cli) and point the Taskfile at it.
   - Fill in `ci.yaml` with pytest, schema validation and offline fixture re-grading.

   Every option except 1 shares this step, so it carries no regret.
2. **Capture without an orchestrator.** `valuator record` writes `agent_learning` rows directly through a migration-managed schema. This is improvement-loop M0 and M1 without building n8n workflow A.
3. **Dagster on `mlops`,** deployed once by homelab for both factories.
   - Add the `agent_evals` code location: `suite_run`, the nightly schedule, and asset checks.
   - Add `candidate_compare` along with the candidate-deployment mechanism (gap 1 below).
4. **Then propose and observe** (improvement-loop M3 to M5). n8n keeps notifications and the triage form.

**What would make us revisit:**

- If Dagster isn't deployed by the time step 3 is due, run step 3 on GitHub Actions with a self-hosted runner, which is Option 1's execution path, and keep `valuator` unchanged.
- If the loop starts needing durable multi-day timers, or every agent task (not just evals) needs durable tracking, move to Option 3. The package boundary makes that a change of orchestrator, not a rewrite.

## Gaps and additional work (apply to every option)

1. **There is no way to deploy a candidate.** Both stories call for running baseline and candidate on the same cases, but nothing describes how a candidate revision runs alongside the baseline. Proposal:
   - Publish agent charts to GHCR per infrastructure ADR 0003, so each one has an OCI digest.
   - Install the candidate as `<agent>-cand-<shortsha>` in an `ai-eval` namespace with its own A2A endpoint, using the same ModelConfig and MCP bindings.
   - Tear it down after the comparison.
   - `cd.yaml` (empty today) must publish PR-tagged charts.
2. **Capacity control.** Eval fan-out has to be bounded by the Substrate worker count and must stay off the single GPU during chat hours. The stories don't mention a concurrency limit.
3. **There is no agent version identity.** `agent_revision` in the event contract has nothing to point at until charts and skills are published by digest.
4. **Two run-record schemas.** The software factory defines its own run record keyed by `trace_id` (`platform/ai/factories/software/docs/architecture.md`, "Run record"). The improvement loop defines another keyed by `run_id`. Merge them into one `valuator.records` contract before either is implemented.
5. **The sealed holdout isn't sealed.** "Improvement author cannot inspect held-out sets" needs a mechanism:
   - Put the sets in a separate private repo or SOPS-encrypted files that only the eval runner's service account can read.
   - Exclude that repo from the author agent's GitHub App.
   - Add CODEOWNERS on `agents/*/evals/**` and `valuator/gates/**`.
6. **There are no sanitized trace fixtures.** The offline layer (story test layer 2) needs committed, redacted `trace.otlp.json` fixtures per suite. That requires `valuator.redact` first.
7. **Judge independence.** LLM-as-judge graders must use a different model or vendor than the agent under test (`tree/.../34-agent-harness-verification-quality.md` §4.1). The default kagent model is `gpt-4o-mini`. Route judges through `ai-gateway` with a distinct ModelConfig.
8. **Eval cost attribution.** Tag eval traffic (header or label) so the cost-management story's `ai-gateway` accounting separates eval spend from real use.
9. **Statistics.** At least 3 trials per stochastic case (tree doc 39 §7.1). Record pass^k as well as the mean, and store baselines per `agent × revision × eval_set_sha256`. The improvement-loop story is right that 3/3 proves nothing on its own.
10. **Hygiene to do now:**
    - Add `.eval-runs/` to `platform-agents/.gitignore`.
    - Keep the agentevals HTTPRoute on `homelab-internal-gateway` only. Add Gateway auth if the LAN stops being trusted.
    - Add `eval_set.json` for `architect` and `research-agent`. Their EXACT configs have nothing to score.
    - Fix `platform/ai/README.md`, which says kagent 0.10.3. The overlay runs 1.0.1 with Substrate enabled.
11. **agentevals upgrade.** Before moving from 0.12.0 to 0.16.x, re-check `GET /api/streaming/sessions/{id}/otlp`, the session grouping precedence, and the run-history API. Pin the CLI to the chart version.
12. **Kill switch.** A single flag (ConfigMap or Dagster sensor toggle) that pauses propose and observe without stopping the evals themselves.

### Fitness functions (CI in `platform-agents`)

- Every `agents/*/chart` has a matching `agents/*/evals/eval_set.json` with at least 2 cases. Every `eval_config.yaml` points at an eval set that exists.
- Every tool name referenced in `eval_set.json` appears in that agent's chart tool bindings.
- `agentevals-cli` in `uv.lock` matches the agentevals chart version pinned in the homelab overlay.
- Orchestrator code (Dagster definitions, n8n exports, Argo templates) contains no scoring or gating logic. It may only call `valuator`. Enforce this with an import and grep check.
- No `*.otlp.json` outside `tests/fixtures/` is ever committed (pre-commit hook).
- Every persisted `RunRecord` has a non-null `agent_revision` digest and `eval_set_sha256`. Enforce this with a schema test and a DB `CHECK`.

## Consequences

### Positive

- One home for agent definitions, evals, graders and harness. The homelab duplication goes away, and homelab keeps only infrastructure (consistent with infrastructure ADR 0001).
- Correlation, polling, gates and records become typed, unit-tested Python instead of bash+jq and n8n JSON. Fail-closed behavior gets tested rather than assumed.
- The orchestrator becomes replaceable. Taskfile, CI, Dagster, and later Temporal all call the same `valuator` CLI.
- Model and agent promotion share one orchestrator, one lineage view and one set of gate semantics. This delivers the "shared evals" promise in `platform/ai/README.md`.
- Candidate deployment, capacity limits and holdout sealing are designed in up front rather than found missing at M4.

### Negative

- Partially reverses the stories' "no Python client" decision. That is more code to own, though it still has no kagent CLI dependency.
- Steps 3 and later depend on Dagster being deployed on `mlops`, which hasn't happened. If Model Factory slips, the agent loop slips too, unless the GitHub Actions fallback is used.
- Dagster sensors poll (around 30 seconds) rather than react to events, and Dagster has no durable timers or signals. Long human waits are modeled as GitHub state plus a sensor, which is less explicit than Temporal's `ImprovementWorkflow`.
- n8n's role shrinks. The improvement-loop story's five workflows are mostly not built, and that story needs rewriting.
- Ephemeral candidate releases in `ai-eval` consume Substrate workers and GPU time that would otherwise serve real use.
- The agentevals upgrade (0.12 to 0.16) is a separate piece of work with its own verification.

## Resources

### Internal Resources

- `homelab/.ai/stories/agent-evaluations.md`, `homelab/.ai/stories/improvement-loop.md`, `homelab/.ai/stories/task-framework.md`
- `platform-agents/.taskfiles/evals/` and `.taskfiles/learning/` (the harness; the original homelab copy was removed 2026-12-04)
- `homelab/platform/ai/kubernetes/overlays/mlops/kustomization.yaml` (agentevals 0.12.0, kagent 1.0.1, Substrate worker pool)
- `homelab/platform/ai/kubernetes/routes/agentevals-http-route.yaml`
- `platform/ai/agents/agents/sre-agent/evals/`, `platform/ai/agents/packages/valuator/`, `platform/ai/agents/.github/workflows/`
- `platform/ai/README.md`, `platform/ai/factories/software/docs/architecture.md`
- `platform/ai/factories/model/docs/adr/0001-dagster.md`, `0005-rented-compute.md`
- `platform/infrastructure/docs/adr/0001-polyrepo-infrastructure-catalog.md`, `0003-oci-charts-in-ghcr.md`
- Knowledge tree:
  - `tree/infrastructure/kubernetes/ai/ai-agents/39-agent-harness-testing-benchmark.md`
  - `tree/infrastructure/kubernetes/ai/ai-agents/34-agent-harness-verification-quality.md`
  - `tree/infrastructure/kubernetes/ai/agent-runtime/08-durable-agent-execution-temporal.md`
  - `tree/infrastructure/kubernetes/ai/agent-runtime/14-agent-evaluation-benchmarks.md`

### External Resources

- [agentevals v0.12.0 OTLP session export](https://github.com/agentevals-dev/agentevals/blob/v0.12.0/docs/otel-compatibility.md)
- [agentevals custom evaluators](https://github.com/agentevals-dev/agentevals/blob/v0.12.0/docs/custom-evaluators.md)
- [agentevals-cli on PyPI (0.16.1 current)](https://pypi.org/project/agentevals-cli/)
- [Solo.io agentevals announcement](https://www.solo.io/press-releases/introducing-new-agentic-open-source-project-agentevals)
- [ZenML: Temporal alternatives for durable execution and agent workflows](https://www.zenml.io/blog/temporal-alternatives)

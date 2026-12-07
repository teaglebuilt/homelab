# agent-learning workflows

n8n side of the improvement loop (`.ai/stories/improvement-loop.md`, ADR `.ai/adr/0001`).
Event contract, migrations and the emitter live in `teaglebuilt/platform-agents` under `learning/`.

| Workflow | File | Status |
| --- | --- | --- |
| A `agent-learning-capture` | `capture.json` | Built, tested locally against n8n 2.33.0 |
| B `agent-learning-triage` | | Not started |
| C `agent-learning-propose` | | Not started |
| D `agent-learning-verify` | | Not started |
| E `agent-learning-observe` | | Not started |

## A: capture

`POST /webhook/agent-learning-capture` → raw body + `X-Learning-Timestamp` / `X-Learning-Signature`
→ `SELECT agent_learning.ingest_signed($1,$2,$3)`.

Postgres checks the HMAC and the 300 s freshness window and inserts idempotently on `event_id`.
The webhook secret is stored only in `agent_learning.webhook_keys` (owner-only); n8n logs in as
`agent_learning_ingest`, which can execute `ingest_signed` and nothing else.

| Response | Meaning | Emitter retries? |
| --- | --- | --- |
| 200 `inserted` / `duplicate` | Recorded, or already recorded | — |
| 400 `malformed` | Missing body, timestamp or signature | No |
| 401 `unauthorized` | Bad signature or stale timestamp | No |
| 422 `rejected` | Event violates the contract or a DB constraint | No |
| 503 `unavailable` | Anything else (DB down, …) | Yes (3×); event stays in `RUN_DIR/event.json` |

## Deploy

Run from `homelab/` unless noted. Order matters: the roles must exist before the
migrations so `0002` can grant `agent_learning_ingest`.

1. **Database, roles, secrets** (`platform/data/kubernetes/apps/postgres`): CNPG managed roles
   `agent_learning` and `agent_learning_ingest`, `Database agent_learning` with `pgcrypto`, and the
   SOPS secrets `pg-agent-learning-secret`, `pg-agent-learning-ingest-secret` (reflected to
   `automation`) and `agent-learning-webhook`.

   ```bash
   task platform:data:deploy CLUSTER=application
   kubectl --context application -n data get database agent-learning
   ```

2. **Migrations and webhook key** (from `platform/ai/agents`). The port-forward to
   `postgres-rw` tends to exit after one client disconnects; restart it before each task if
   you get `Connection refused`. The tasks never echo `DATABASE_URL`.

   ```bash
   kubectl --context application -n data port-forward svc/postgres-rw 15432:5432 &
   OWNER_PW=$(kubectl --context application -n data get secret pg-agent-learning-secret -o jsonpath='{.data.password}' | base64 -d)
   export DATABASE_URL="postgresql://agent_learning:${OWNER_PW}@127.0.0.1:15432/agent_learning"
   task learning:migrate
   export LEARNING_WEBHOOK_SECRET=$(sops -d --extract '["stringData"]["secret"]' \
     ../../../homelab/platform/data/kubernetes/apps/postgres/agent-learning-webhook.enc.yaml)
   task learning:set-key
   ```

3. **n8n credential**: in the n8n UI create a Postgres credential named `agent_learning_ingest`:
   host `postgres-rw.data.svc.cluster.local`, database `agent_learning`, user
   `agent_learning_ingest`, password from the `pg-agent-learning-ingest-secret` Secret in
   `automation`, SSL disabled (same as n8n's own DB connection).

4. **Workflow**: import `capture.json`, select the credential on **Verify and ingest**, publish.

5. **Smoke test** (from `platform/ai/agents`):

   ```bash
   export LEARNING_WEBHOOK_URL=http://n8n.homelab.internal/webhook/agent-learning-capture
   task learning:ingest RUN_DIR=.eval-runs/<id>   # build + send: expect {"result":"inserted"}
   task learning:emit RUN_DIR=.eval-runs/<id>     # resend same event: expect {"result":"duplicate"}
   ```

## Notes

- `learning:ingest` rebuilds the event with a new `event_id`; resending a run that is already
  recorded that way is rejected (422, duplicate `run_id`). Use `learning:emit` to resend as-is.

- n8n here runs with `N8N_BLOCK_ENV_ACCESS_IN_NODE=false`, so any workflow's Code node can read
  `n8n-secrets`. Keeping the webhook key in Postgres means this workflow adds nothing to that.
- The webhook is internal-only: the external route (`n8n.teaglebuilt.tech`,
  `apps/n8n/external-httproute.yaml`) exposes only the exact OAuth callback paths
  `/rest/oauth{1,2}-credential/callback`. Keep `/webhook/*` off that route; if it is ever added,
  signatures and the freshness window still apply, but the database becomes internet-facing.

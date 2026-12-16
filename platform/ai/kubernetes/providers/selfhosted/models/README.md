# Self-hosted vLLM model profiles

One GPU → one loaded checkpoint. Profiles are **kustomize Components** that
patch `Deployment/vllm-selfhosted` args + labels.

`--served-model-name` stays `vllm-selfhosted` so `ModelConfig/llmd-vllm-config`
and agentgateway routes never change when you switch weights.

## Profiles (4070 SUPER 12GB)

| Directory | Hugging Face id | Tool calling | Notes |
|-----------|-----------------|--------------|-------|
| `qwen25-coder-14b-awq` | `Qwen/Qwen2.5-Coder-14B-Instruct-AWQ` | plugin + jinja via `qwen25-coder-tools` | Best coding; 4k context (overhead-bound) |
| `qwen25-coder-7b-awq` | `Qwen/Qwen2.5-Coder-7B-Instruct-AWQ` | plugin + jinja via `qwen25-coder-tools` | Faster coding; 32k context |
| `qwen3-8b-awq` | `Qwen/Qwen3-8B-AWQ` | built-in `hermes` + `qwen3` reasoning | No extra mounts |
| `qwen35-4b-heretic` | local, from `Qwen/Qwen3.5-4B` | **none yet** (see below) | Decensored; pins its own vLLM |

## `qwen35-4b-heretic`

Not a Hugging Face id. The weights are produced locally by the Heretic job in
`../../../jobs/heretic` and read from `/data/models/qwen35-4b-heretic` on `vllm-pvc`,
so **the profile does not start until that job has written a model.** The recipe,
sizing math and trial-selection workflow live in the model factory at
`platform/ai/factories/model/catalog/modifiers/heretic/`.

This profile deviates from the others, deliberately:

- **It pins its own image.** `qwen3_5` needs vLLM >= 0.17 and the shared
  `deployment.yaml` is on v0.13.0. Pinning here instead of in the base keeps the
  Qwen2.5-Coder parser plugin — whose import shims only reach ~0.15 — and the
  working profiles untouched. Only one profile runs at a time, so nothing else
  sees v0.35.0.
- **No `--kv-cache-dtype fp8`.** Qwen3.5 is hybrid Gated DeltaNet and is the first
  architecture needing two KV cache groups, with a float32 SSM state. fp8 KV is
  untested there and unnecessary: only 8 of 32 layers hold a real KV cache, about
  32 KiB/token, so 32k context costs ~1 GiB.
- **No `--enable-prefix-caching`.** Prefix reuse across a recurrent state is not
  something to assume works.
- **No tool or reasoning parser.** `--enable-auto-tool-choice` requires
  `--tool-call-parser`, and an invalid parser name is a hard startup failure. Check
  what the pinned image actually offers before adding them:
  `kubectl -n ai exec deploy/vllm-selfhosted -- vllm serve --help | grep -A20 tool-call-parser`.

Every flag here is accepted by v0.35.0 — a 2026-12-14 bring-up reached
`create_engine_config`, which is past argument parsing, so `--language-model-only`
exists in this image. Whether it does the right thing is unconfirmed until the model
actually loads; the fallback is `--limit-mm-per-prompt '{"image":0,"video":0}'`.

**Order matters.** The weights have to exist before this profile is made active, or
vLLM crashloops on `HFValidationError: Repo id must be in the form ...` — transformers
falls back to Hub resolution when the local directory is missing, so the error never
mentions the real problem. The `await-weights` init container now fails with a plain
message instead. Build order:

1. `task build-heretic` in the model factory, then pin the digest in the job
2. `task platform:ai:heretic:run` (scales vLLM to 0 itself; the GPU is singular)
3. only then switch `components:` to this profile and deploy

The result is an alignment-stripped model. Nothing about this profile changes
ingress — `ModelConfig/llmd-vllm-config` and the agentgateway routes are unchanged
because `--served-model-name` stays `vllm-selfhosted` — so whatever can already reach
the selfhosted endpoint can reach this. Worth a thought before switching to it.

## Optional tool assets (`qwen25-coder-tools`)

Qwen2.5-**Coder** does not speak Hermes `<tool_call>` — it needs the out-of-tree
`qwen2_5_coder` parser + few-shot chat template. Those files live in
`qwen25-coder-tools/` and are **only** mounted when a profile lists that
directory under its own `components:`.

```
qwen25-coder-7b-awq/kustomization.yaml
  components:
    - ../qwen25-coder-tools   # ConfigMap → /opt/vllm-parsers
  patches: [patch.yaml]       # --tool-parser-plugin / --chat-template args
```

Profiles that use a built-in parser (e.g. `qwen3-8b-awq`) omit that component,
so no ConfigMap or volume appears on the Deployment.

## Switch

Edit `../kustomization.yaml` — keep **exactly one** entry under `components:`:

```yaml
components:
  - models/qwen25-coder-14b-awq
```

Or:

```bash
task platform:ai:vllm:model -- qwen25-coder-7b-awq
task platform:ai:vllm:model:list
```

Then redeploy the AI overlay (`task platform:ai:deploy CLUSTER=mlops`).

## Add a profile

1. Copy an existing `models/<name>/` directory.
2. Edit `patch.yaml` (`--model`, parsers, `--max-model-len`, labels).
3. If you need custom parser files, add `components: [../qwen25-coder-tools]`
   (or a new tools Component) and point `--tool-parser-plugin` /
   `--chat-template` at `/opt/vllm-parsers/...`.
4. Point the parent `components:` at the new directory.

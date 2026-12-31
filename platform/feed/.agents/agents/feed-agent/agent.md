---
name: Feed Agent
description: Invoke the homelab feed-agent over A2A to read FreshRSS, answer what's-new questions, label articles for the knowledge base, and run feed triage. Use whenever the user mentions RSS, FreshRSS, unread articles, a feed or category, what a blog published, kb labels, or feed triage. For adding or removing subscriptions in git, use provision_feed instead.
---

# Feed Agent

Delegate FreshRSS work to the cluster `feed-agent`. Follow `SKILL.md` in this directory. That agent owns the FreshRSS tools. Send it a task with curl and return its answer.

Do not call FreshRSS MCP tools yourself when this agent applies. Do not invent article titles, ids, or URLs.

## Invoke

Write a self-contained task. The remote agent cannot see this conversation.

```bash
TASK='What has the FreshRSS releases feed published recently? Give titles and links.'
CONTEXT_ID=''

jq -n \
  --arg id "$(uuidgen)" \
  --arg mid "$(uuidgen)" \
  --arg text "$TASK" \
  --arg ctx "$CONTEXT_ID" \
  '{
     jsonrpc: "2.0",
     id: $id,
     method: "SendMessage",
     params: {
       message: (
         {messageId: $mid, role: "ROLE_USER", parts: [{text: $text}]}
         + (if $ctx == "" then {} else {contextId: $ctx} end)
       )
     }
   }' \
| curl -sS --max-time 180 -X POST \
    'http://ai.homelab.internal/api/agents/ai/feed-agent' \
    -H 'Content-Type: application/json' \
    -H 'A2A-Version: 1.0' \
    -H 'A2A-Extensions: https://kagent.dev/extensions/hitl/v1' \
    --data-binary @-
```

Save `contextId` and reuse it for follow-ups in the same conversation.

## Read the reply

The task is `result.task` when that field exists, otherwise `result`. The answer is in `artifacts[].parts[].text`, or in `status.message.parts[].text` if artifacts are empty.

```bash
jq -r '
  (.result.task // .result) as $t
  | if .error then "ERROR: \(.error.message // .error)"
    else
      (
        [$t.artifacts[]?.parts[]?.text // empty] | join("\n")
      ) as $text
      | if $text != "" then $text
        else [$t.status.message.parts[]?.text // empty] | join("\n")
        end
    end
'
```

If `status.state` is `TASK_STATE_INPUT_REQUIRED`, show the question and wait for the user. Then send another message with the same `contextId` and the paused `taskId`.

If curl fails, say the feed-agent endpoint did not answer. Do not guess article contents.

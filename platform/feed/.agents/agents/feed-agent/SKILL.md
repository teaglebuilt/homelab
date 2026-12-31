---
name: feed-agent
description: Invoke the homelab feed-agent over A2A to read FreshRSS, answer what's-new questions, label articles for the knowledge base, and run feed triage. Use this whenever the user mentions RSS, FreshRSS, unread articles, a feed or category, what a blog published, kb / kb-skip labels, sending an article to the knowledge base, or feed triage. For adding or removing subscriptions in git, use provision_feed instead.
---

# Feed Agent

Delegate FreshRSS work to the cluster `feed-agent`. That agent owns the FreshRSS tools. This skill only sends it a task and returns its answer.

Do not call FreshRSS MCP tools yourself when this skill applies. Do not invent article titles, ids, or URLs.

## When to invoke

Invoke for:

- what's new on a feed, category, or topic
- unread counts or inbox status
- reading or summarizing articles
- starring, labelling, or promoting an article with `kb`
- why an article was not stored (`kb-failed`)
- a triage request

Do not invoke for:

- adding, editing, or removing entries in `feeds.yaml` — use `provision_feed`
- questions that have nothing to do with the reader

## Endpoint

```
POST http://ai.homelab.internal/api/agents/ai/feed-agent
```

Required headers:

- `Content-Type: application/json`
- `A2A-Version: 1.0`
- `A2A-Extensions: https://kagent.dev/extensions/hitl/v1`

The agent card is at:

```
GET http://ai.homelab.internal/api/agents/ai/feed-agent/.well-known/agent-card.json
```

## Invoke

Write a self-contained task. The remote agent cannot see this conversation. Include the feed or category name, the time window, and whether the user wants titles, links, full text, or a label change.

Build the JSON with `jq` so quotes in the task cannot break the request. Replace the task text. Omit `contextId` on the first turn.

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

Save `result.task.contextId` (or `result.contextId`) and pass it on later turns in the same conversation.

## Read the reply

`SendMessage` returns JSON-RPC. The task is `result.task` when that field exists, otherwise `result`.

1. If the body has `error`, report the error and stop.
2. Read `status.state`.
3. Take the answer from `artifacts[].parts[].text`. If that is empty, use `status.message.parts[].text`.
4. Show the agent's answer to the user. Keep titles and URLs the agent returned.

Useful extractor:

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

## Pauses

If `status.state` is `TASK_STATE_INPUT_REQUIRED`, the agent is waiting for a person. Show the question or the tool it wants to run. After the user answers, send another `SendMessage` with the same `contextId`, the paused `taskId`, and the user's reply.

Do not approve marking articles read unless the user asked to mark them read.

## Subscriptions

`feed-agent` cannot subscribe or unsubscribe. If the user asks to add a feed, either use `provision_feed` or send the request anyway and return the `feeds.yaml` entry the agent proposes.

## Failures

If curl fails or the card request does not return JSON, say the feed-agent endpoint did not answer and include the HTTP status or curl error. Do not guess article contents.

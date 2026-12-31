---
name: manage_feed
description: Read, label and triage articles in the running FreshRSS through the freshrss MCP tools, and promote articles into the knowledge base with the `kb` label. Use for "what's new on X", "what did <feed> publish", starring or labelling articles, sending an article to the knowledge base, or checking why an article was not stored. For adding or removing subscriptions, use provision_feed instead.
---

# Manage Feed

FreshRSS is the inbox: it polls every feed in `feeds.yaml` every 20 minutes and
keeps read, star and label state per article. The knowledge base is the
library. Articles move from one to the other only through labels.

```
FreshRSS ──label kb──▶ rss2kb CronJob (application, knowledge repo)
                       markdown (feed body or Firecrawl) → kb-api POST /v1/documents
                       → tree/feeds/<category>/<feed>/<slug>.md
                       → label kb-done (kb removed)   or kb-failed
```

## Labels

| Label | Meaning | Set by |
|---|---|---|
| `kb` | Queue: store this article | you, the user, feed-agent triage |
| `kb-skip` | Triage decided not to store it | feed-agent triage |
| `kb-done` | Stored in the knowledge base | rss2kb |
| `kb-failed` | Permanent failure (empty page, kb-api rejected it) | rss2kb |

Starring an article also promotes it, and folders listed in
`RSS2KB_CATEGORIES` (GitHub Releases) are promoted without triage: final
releases published in the last 72h, not moving tags or pre-releases.
YouTube entries are handed to video2vec, which stores the transcript.

## Tools

Stream selectors are mutually exclusive: pass exactly one of `feed_id`,
`category`, `label`, or `stream` to `list_articles`. Names are matched
literally, including case, and a wrong name returns an empty list rather than
an error; confirm it with `list_categories`.

| Task | Calls |
|---|---|
| What's new on a topic | `list_categories` → `list_articles(category, filter: "all", since)` |
| What a feed published | `list_feeds` → `list_articles(feed_id, filter: "all")` |
| Send articles to the knowledge base | `mark_articles(article_ids, add_labels: ["kb"])` |
| Why wasn't it stored | `list_articles(label: "kb-failed", filter: "all")`; rss2kb's CronJob log has the reason |
| Retry a failure | `mark_articles(ids, remove_labels: ["kb-failed"], add_labels: ["kb"])` |

`mark_articles` answers `OK` whether or not FreshRSS recognised the ids. Use
ids exactly as `list_articles` returned them.

Marking articles read is irreversible and needs a `confirm_token` round trip
with the user's approval. Triage never marks anything read.

## Triage

The `feed-agent-triage` CronJob (mlops, namespace `ai`) sends the agent one
request every 2 hours:

```json
{"task": "triage", "since": "<now - 3h>", "limit": 40,
 "exclude_categories": ["GitHub Releases"]}
```

The agent lists unread articles in that window, drops ones that already carry a
`kb*` label, and labels each of the rest `kb` or `kb-skip` against the interests
in `agent/chart/values.yaml`. To change what gets promoted, edit `interests`
there, not the prompt.

Run it by hand:

```bash
kubectl --context mlops -n ai create job --from=cronjob/feed-agent-triage triage-manual
kubectl --context mlops -n ai logs -f job/triage-manual
```

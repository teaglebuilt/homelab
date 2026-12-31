---
name: provision_feed
description: Add, edit, or remove feeds in feeds.yaml and regenerate the OPML seeds in feeds/ that provision FreshRSS. Use when curating feed sources, adding a blog/YouTube channel/GitHub release feed, reorganizing categories or packs, or when feeds/*.opml is out of date. For reading articles from a running FreshRSS, use manage_feed instead.
---

# Provision Feed

`feeds.yaml` is the source of truth for every subscription. `feeds/*.opml` is
generated from it and imported into FreshRSS at pod start. Never hand-edit
`feeds/*.opml` — the next generator run overwrites it.

## Pipeline

```
feeds.yaml  ──scripts/build_opml.py──▶  feeds/<pack>.opml
                                            │
                                            ▼
                      configMapGenerator ──▶ freshrss-opml ConfigMap
                                            │
                                            ▼
                 provision.sh imports every /opml/*.opml on pod start
```

Import is idempotent: FreshRSS deduplicates by `xmlUrl`, so re-importing on
every start converges to the declared state. Removing a feed from `feeds.yaml`
does **not** unsubscribe it from a running instance — delete it in FreshRSS
(or via the `unsubscribe_feed` MCP tool) as well.

## Schema

```yaml
rss:
  - name: Observability          # becomes the FreshRSS category
    pack: engineering            # required; selects the output file
    feeds:
      - name: Grafana Labs Blog  # required
        type: rss                # rss | youtube | podcast | github-releases | json-feed | website
        url: https://grafana.com/blog/rss/   # required; the feed URL
        website: https://grafana.com/blog    # optional; defaults to url
        priority: high           # high | medium | low — curation metadata only
        tags: [observability, grafana]       # curation metadata only
        notes: ...               # optional; free-text follow-up
```

`priority`, `tags`, and `notes` are curation metadata. They are **not** emitted
into OPML — FreshRSS has no field for them.

### Packs

A pack is one output file. Categories sharing a `pack` become sibling
`<outline>` groups in `feeds/<pack>.opml`.

| Pack | Categories |
|------|-----------|
| `ai` | AI |
| `engineering` | Platform Engineering, Kubernetes & Cloud Native, Linux, Cloud, Observability, Containers, Infrastructure as Code, Networking, Databases, Programming |
| `homelab` | Self-Hosting, Virtualization & Homelab |
| `media` | YouTube, Podcasts |
| `releases` | GitHub Releases |
| `security` | General, Security, Privacy |

Adding a new pack needs no code change — set `pack: <new>` on a category and
the generator creates `feeds/<new>.opml`. It must also be added to the
`configMapGenerator` in `kubernetes/apps/freshrss/kustomization.yaml`, which
lists OPML files explicitly.

## Usage

```bash
python3 scripts/build_opml.py                 # regenerate every pack
python3 scripts/build_opml.py --pack security # one pack
python3 scripts/build_opml.py --check         # exit 1 on drift, write nothing
python3 scripts/build_opml.py --quiet         # suppress skip warnings
```

Run `--check` to confirm `feeds/` matches `feeds.yaml` before deploying.

## What gets skipped

The generator refuses to emit entries FreshRSS cannot fetch, and names each on
stderr:

- `type: website` — a source with no native feed. Track it manually, or add an
  RSS bridge / FreshRSS HTML+XPath scraper, then change the type to `rss`.
- `type: youtube` whose `url` is a handle (`youtube.com/@name`) rather than a
  channel feed. Resolve it first.
- any entry with no `url`.

A skip is a warning, not an error — the run still succeeds.

## Adding a feed

1. Find the category in `feeds.yaml`, or add one with a `name` and a `pack`.
2. Append the entry. Verify the URL actually serves a feed before adding it:
   ```bash
   curl -sSI https://example.com/feed/ | head -5
   ```
3. Regenerate and confirm the count moved:
   ```bash
   python3 scripts/build_opml.py
   ```
4. Commit `feeds.yaml` and the changed `feeds/*.opml` together.

### URL patterns

| Source | Feed URL |
|--------|----------|
| YouTube channel | `https://www.youtube.com/feeds/videos.xml?channel_id={ID}` |
| GitHub releases | `https://github.com/{owner}/{repo}/releases.atom` |
| GitHub commits | `https://github.com/{owner}/{repo}/commits.atom` |
| Reddit | `https://www.reddit.com/r/{sub}/.rss` |
| Mastodon account | `https://{instance}/@{user}.rss` |
| Mastodon hashtag | `https://{instance}/tags/{tag}.rss` |
| Bluesky | `https://bsky.app/profile/{handle}/rss` |
| Hacker News | `https://hnrss.org/frontpage` |
| Stack Overflow tag | `https://stackoverflow.com/feeds/tag/{tag}` |
| arXiv | `https://arxiv.org/rss/{category}` |
| Substack | `https://{name}.substack.com/feed` |
| DEV.to tag | `https://dev.to/feed/tag/{tag}` |

For a YouTube channel ID: open the channel, view source, search `channelId`.

## Deploying

`kubernetes/apps/freshrss/kustomization.yaml` reads the packs directly out of
`feeds/`, so there is no copy step:

```yaml
configMapGenerator:
  - name: freshrss-opml
    files:
      - ../../../feeds/ai.opml
      - ../../../feeds/engineering.opml
      - ../../../feeds/homelab.opml
      - ../../../feeds/media.opml
      - ../../../feeds/releases.opml
      - ../../../feeds/security.opml
      - opml/.checksum
```

These out-of-root paths need `--load-restrictor LoadRestrictionsNone`; the
Taskfile's `KUSTOMIZE_FLAGS` already passes it. A build without it fails with
`file ... is not in or below ...`.

**A new pack must be added to this list.** The generator writes it to `feeds/`,
but nothing imports it until it appears here.

`opml/.checksum` is the only remaining file under `opml/` and is what restarts
the pod — a `replacements:` block copies it into the Deployment's
`checksum.opml` annotation. If the checksum does not change, no new pod
starts and `provision.sh` never re-imports.

```bash
task platform:feed:gen-opml              # regenerate packs + checksum
task platform:feed:check-opml            # verify feeds/ matches feeds.yaml
task platform:feed:deploy CLUSTER=application
```

`deploy` runs `gen-opml` as a dependency. It is fingerprinted on `feeds.yaml`,
`scripts/build_opml.py`, and `provision.sh`, so an unchanged tree is a no-op
and deploys do not churn the checksum.

### Cluster split

| Overlay | Resources |
|---------|-----------|
| `overlays/application` | FreshRSS Deployment, Service, PVC, OPML ConfigMap |
| `overlays/mlops` | `freshrss-mcp` Deployment + Service only |

`freshrss-mcp` is **not** in the application overlay, though `deploy` waits on
its rollout when `CLUSTER=application`. It currently runs in the application
cluster unmanaged, so the wait passes; on a rebuilt cluster it would hang for
180s. Fix the overlay before trusting a from-scratch deploy.

## Output format

OPML 2.0, two-space indent, no timestamp in `<head>` — output is byte-stable so
diffs show only real feed changes and `--check` is reliable. Feed and category
order follows `feeds.yaml`.

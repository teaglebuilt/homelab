# 0003 — Research egress and compartmentation ("privacy stack")

**Status:** Proposed
**Date:** 2026-12-13
**Deciders:** dteagle
**Related:** `platform/downloads/compose.yaml` (proven gluetun pattern), `platform/research/kubernetes/apps/searxng/`, `docs/network.md` (VLAN/zone layout), `tf_modules/algo_vpn/` (unwired)

## Context

`platform/research/` runs SearXNG, a research agent and a scraping path. Collection traffic
and search queries currently leave the house from the home ISP address, unsegmented from
everything else on the network. The ask is "what can we do to build a privacy stack."

The framing that matters: **a homelab can build the compartmentation half of a privacy stack
and cannot build the egress half.** A residential address traces to a billing identity and is
*stable*, which makes it a better long-term identifier than a rotating datacenter address, not
a worse one. Any design that terminates research egress on owned infrastructure makes
attribution worse. This ADR records that split and what follows from it.

### What exists

- **A proven egress-isolation primitive.** `platform/downloads/compose.yaml` runs gluetun
  (`NET_ADMIN`, `/dev/net/tun`, macvlan, IPv6 disabled, `DOT: on`) with qBittorrent joined via
  `network_mode: "service:gluetun"`. `platform/downloads/Taskfile.yml:27` verifies the exit with
  an `ipinfo.io` fetch from inside the netns. Provider is AirVPN over WireGuard; credentials live
  in a gitignored `platform/downloads/.env` and are passed as Portainer stack env in
  `platform/downloads/terraform/main.tf`.
- **SearXNG**, the largest existing privacy win: metasearch without a logged-in Google/Bing
  session. `image_proxy: false`, `limiter: false`, `public_instance: false`, exposed on an
  internal HTTPRoute only.
- **`platform/research` namespace is already PSS `privileged`**
  (`platform/research/kubernetes/base/namespace.yaml:7-9`), so a gluetun workload admits there
  with no new policy work.
- SOPS/AWS-KMS for secrets, Cilium for network policy, the UDM Pro zone firewall for
  VLAN-level separation, Cloudflare Tunnel for ingress.

### What is missing

1. **SearXNG egresses from the home address.** `settings.yml` sets no `outgoing.proxies` and
   `using_tor_proxy: false`. Every metasearch query — effectively live case notes — goes
   directly to Google/Bing/DDG from the residential IP.
2. **No egress separation for collection workloads.** firecrawl, doc2vec and the research agent
   all exit via the node address.
3. **No browser isolation.** Nothing disposable exists. The most common OPSEC failure — opening
   a subject link in the real, logged-in browser — is unmitigated.
4. **No per-case credential compartment.** SOPS exists; the structure to keep persona
   identifiers from being reused across cases does not.
5. **No exposure log.** Nothing records which identity touched which target when.

### Forces

- **Talos exposes `/dev/net/tun` without a device plugin.** Talos ≥1.8 ships a containerd
  unaffected by the runc 1.2.0 tun removal, which was reverted in runc 1.2.4; the Sidero
  device-plugin guide explicitly notes `generic-device-plugin` is no longer needed for tun/tap.
  Clusters here are Talos `v1.11.5` (application) and `v1.14.2` (mlops). This removes the
  prerequisite that would otherwise have blocked a gluetun workload in-cluster.
- **Kubernetes has no `network_mode: "service:X"`.** The compose pattern ports to either a
  gluetun *sidecar in the same pod* (shared netns) or a *shared proxy Service*. SearXNG
  supports the latter natively via `outgoing.proxies`, gluetun serves it via `HTTPPROXY=on`
  (:8888) and `SHADOWSOCKS=on` (:8388 tcp/udp).
- **`homelab.internal` resolves to the gateway VIP (.249), which serves only 80/443.** An
  in-cluster proxy must be addressed by Service DNS (`gluetun.research.svc`), not by the
  internal hostname. This already broke OpenWebUI→Qdrant once.
- **A datacenter ASN is blocked harder than a residential one.** eBay, Facebook and the
  Craigslist RSS path are already blocked from the cluster; routing them through a commercial
  VPN makes that worse, not better. The working paths found so far (Craigslist JSON API,
  Reddit RSS) and archive sources are the real answer for collection.
- **Residential proxy pools are mostly non-consensual.** Pools assembled from consumer devices
  enrolled through bundled SDKs are an ethical problem and arguably a legal one. Out of scope.
- **Cloudflare already sees ingress and DNS resolution.** Any doc claiming "privacy" must say so.
- `tf_modules/algo_vpn/` is referenced nowhere outside itself. It provisions AlgoVPN onto a
  rented VPS via `null_resource` + `remote-exec` — a datacenter address billed to a real name.

### Current state

```mermaid
flowchart LR
    subgraph lan["192.168.2.0/24"]
        searx["SearXNG<br/>research ns"]
        agent["research-agent<br/>firecrawl / doc2vec"]
        qbit["qBittorrent"]
        glue["gluetun<br/>AirVPN WG"]
    end
    udm["UDM Pro"]
    isp["Home ISP<br/>residential ASN"]

    qbit --> glue --> isp
    searx --> udm
    agent --> udm
    udm --> isp
    isp --> goog["Google / Bing / DDG"]
    isp --> tgt["Target sites"]

    style glue fill:#2d6a4f,color:#fff
    style isp fill:#9b2226,color:#fff
```

Only torrent traffic is isolated. Search and collection — the traffic that actually reveals
investigative intent — take the direct path.

## Considered

### 1. Shared egress proxy in `research` (closest to home)

Generalize the proven gluetun pattern: one gluetun Deployment in the `research` namespace with
`HTTPPROXY=on`, fronted by a ClusterIP Service. SearXNG gets
`outgoing.proxies: {all://: http://gluetun.research.svc.cluster.local:8888}`; other collection
pods get `HTTP_PROXY`/`HTTPS_PROXY`. Credentials via SOPS, not a `.env`. Exit verified by the
same `ipinfo.io` check the downloads Taskfile already uses.

**Architecture** — one new workload, one Service, one settings key, no CNI changes, no new
platform concepts. Fixes gap 1 completely and gap 2 for anything that honours proxy env vars.

```mermaid
flowchart LR
    searx["SearXNG"] -->|outgoing.proxies| svc
    fc["firecrawl / agent"] -->|HTTP_PROXY| svc
    svc["Service gluetun.research:8888"] --> glue["gluetun pod<br/>NET_ADMIN + /dev/net/tun"]
    glue -->|WireGuard| vpn["Commercial VPN exit"]
    vpn --> net["Internet"]
    qbit["qBittorrent (unchanged)"] --> glue2["gluetun (downloads, compose)"]
```

Gluetun's health check kills the proxy when the tunnel drops, so a tunnel failure fails the
query rather than leaking it — the fail-closed property that makes this worth doing at all.

### 2. Cilium egress gateway on a dedicated tunnelling node (shiniest)

Enable `egressGateway` in Cilium and pin research namespace traffic to a node that holds a
WireGuard tunnel, giving transparent per-namespace egress with no application config.

**Rejected.** `CiliumEgressGatewayPolicy` only chooses *which node address* is used — it does
not change ASN, so it buys identity separation inside the LAN and nothing against an external
observer unless that node also tunnels out, at which point it is option 1 with a CNI feature
flag, BPF masquerade requirements and a new single point of failure bolted on. It also means
turning on a datapath feature on clusters that are currently working, for a benefit option 1
already delivers. Over-engineering.

### 3. Full compartmentation platform (long term, clean slate)

Ignoring what exists: a tiered egress broker (clean → VPN → consumer link) selected per task, a
disposable browser workspace reachable only on the LAN and visually distinct from the real
browser, per-case encrypted stores with non-reusable persona identifiers, archive-first
collection (Wayback/CT logs/registries before any live fetch), and an append-only exposure log
grading each action clean / anonymous-contact / pseudonymous-contact / attributed.

```mermaid
flowchart TB
    case["Case workspace<br/>per-case SOPS store"]
    arch["Archive-first layer<br/>Wayback · CT logs · registries"]
    brow["Disposable browser<br/>LAN-only, no real sessions"]
    broker["Egress broker"]
    log["Exposure log<br/>append-only, timestamped"]

    case --> arch
    case --> brow
    arch -->|no target contact| clean["Graded: clean"]
    brow --> broker
    broker --> vpn["VPN exit"]
    broker --> consumer["Consumer link"]
    brow --> log
    broker --> log
```

Correct, and most of its value is process rather than infrastructure. The exposure log and
archive-first discipline need almost no code; the browser workspace is a real build.

### 4. Phased: option 1 now, parts of 3 next, never 2 (recommended)

Ship the shared egress proxy first because it is the highest value per line, then add browser
isolation and the exposure log. Leave `algo_vpn` dead.

### Comparison

| | Fixes search leak | Fixes collection leak | New concepts | Changes datapath | Effort |
|---|---|---|---|---|---|
| 1. Shared proxy | yes | partly | 1 workload | no | low |
| 2. Cilium egress GW | no (ASN unchanged) | no | CNI feature | yes | medium |
| 3. Full platform | yes | yes | several | no | high |
| 4. Phased | yes, first | incrementally | 1 then 2 | no | low → medium |

## Decision

Adopt **option 4**.

**Phase 1 — shared egress proxy.** gluetun Deployment + ClusterIP Service in `research`;
SearXNG `outgoing.proxies` pointed at the Service DNS name; WireGuard credentials in SOPS;
exit asserted by an `ipinfo.io` check in `platform/research/Taskfile.yml`. Done when a query
from SearXNG shows the VPN exit and a tunnel kill shows a failed query, not a direct one.

**Phase 2 — collection pods.** Proxy env vars where honoured; a gluetun sidecar in the same
pod where not. `/dev/net/tun` needs no device plugin on these Talos versions, but phase 1
proves that before anything depends on it.

**Phase 3 — process before more infrastructure.** Append-only exposure log, archive-first
check as a documented step ahead of any live fetch, per-case SOPS stores with
never-reused persona identifiers.

**Phase 4 — disposable browser workspace**, LAN-only and visually distinct. Deferred until a
case actually needs a logged-in view; until then the discipline of not opening target links in
the real browser costs nothing.

**Not doing:** Cilium egress gateway; `tf_modules/algo_vpn` (stays unwired, and is a candidate
for deletion in its own change rather than silently here); residential proxy pools; Tor as a
default egress — exit addresses are publicly enumerable, so "someone used Tor to look at this"
draws more attention than an ordinary visit, and platform logins over Tor trigger the
verification challenges that kill an account.

### Scope and limits

This stack is for **observation of public sources**. It is not for authenticating to anything
belonging to a subject, for eliciting private information, or for entering closed systems or
groups on a false pretext. Research personas, if ever created, violate most platforms' terms of
service and get banned, taking collection with them; impersonating a real identifiable person,
or a law-enforcement officer, government official or lawyer, is a different and far more
serious matter that no homelab mandate covers.

## Consequences

### Positive

- Search queries — the most revealing traffic in the stack — stop leaving from an address that
  identifies the household.
- Fail-closed by construction: gluetun's health check takes the proxy down with the tunnel.
- Reuses a pattern already running in production here, with the same verification step.
- One shared proxy rather than a sidecar per workload; SearXNG supports it natively.
- No CNI, Gateway API or cluster datapath changes, so nothing currently working is at risk.

### Negative

- **It will not fix the existing scraping blocks.** A commercial VPN trades a recognised
  residential address for a datacenter address those sites block harder. eBay/Facebook/
  Craigslist-RSS stay blocked; archive and API paths remain the answer.
- Single shared exit means all research traffic correlates to one address — compartmentation
  between cases is not solved, only separation from the household identity.
- The VPN provider becomes a trusted third party with a billing identity attached.
- A second VPN subscription, or sharing the AirVPN account with the downloads stack, which
  correlates research traffic with torrent traffic — a reason to keep them separate.
- Latency and CAPTCHA rates on SearXNG engines will rise; some engines may break.
- Cloudflare still sees ingress and DNS. This ADR does not change that.
- Timing — activity confined to one timezone's waking hours — survives every control here.

## Resources

### Internal Resources

- `platform/downloads/compose.yaml`, `platform/downloads/Taskfile.yml` (gluetun pattern + exit check)
- `platform/downloads/terraform/main.tf` (credential passing via Portainer stack env)
- `platform/research/kubernetes/apps/searxng/settings.yml` (`outgoing:` block)
- `platform/research/kubernetes/base/namespace.yaml` (PSS `privileged`)
- `kubernetes/terraform/{application,mlops}/main.tf` (Talos v1.11.5 / v1.14.2)
- `docs/network.md` (VLAN/zone layout; note its own diagram-vs-table disclaimer)
- `tf_modules/algo_vpn/` (unwired; do not revive)

### External Resources

- [Talos device plugins guide](https://docs.siderolabs.com/kubernetes-guides/advanced-guides/device-plugins) — note that `generic-device-plugin` is not needed for tun/tap on Talos ≥1.8
- [Accessing /dev/net/tun in Kubernetes pods](https://docs.siderolabs.com/talos/v1.8/getting-started/what's-new-in-talos#accessing-/dev/net/tun-in-kubernetes-pods)
- [gluetun](https://github.com/qdm12/gluetun) — `HTTPPROXY=on` (:8888), `SHADOWSOCKS=on` (:8388), `HTTPPROXY_USER`/`HTTPPROXY_PASSWORD`
- [SearXNG settings: `outgoing`](https://docs.searxng.org/admin/settings/settings_outgoing.html) — `proxies`, `using_tor_proxy`
- [Cilium egress gateway](https://docs.cilium.io/en/stable/network/egress-gateway/) — considered and rejected

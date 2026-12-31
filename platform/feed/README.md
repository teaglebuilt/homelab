# RSS Platform

Self-hosted RSS aggregation using [FreshRSS](https://freshrss.org/) with PostgreSQL backend, deployed via Portainer.

## Architecture

```
compose.yaml          # FreshRSS + PostgreSQL stack
terraform/            # Portainer stack deployment
feeds.yaml            # Feed definitions and webhook actions
youtube-subscriptions.yaml  # YouTube channel tracking
youtube-subscriptions.opml  # Generated OPML for import
data/                 # Persistent volumes (gitignored)
```

## Deployment

```bash
# Via Terraform (Portainer)
cd terraform && terraform apply

# Or directly
docker compose up -d
```

## MCP Server

[freshrss-mcp](https://github.com/ni-c/freshrss-mcp) runs beside FreshRSS on the `application` cluster and reuses the `admin-api-password` key from the `freshrss-admin` secret. freshrss-mcp only speaks stdio, so supergateway serves it over Streamable HTTP. Manifests live in `kubernetes/apps/freshrss/mcp/`.

```bash
task platform:feed:deploy CLUSTER=application   # FreshRSS + freshrss-mcp
task platform:feed:deploy CLUSTER=mlops         # ClusterMesh Service for freshrss-mcp
task platform:ai:deploy CLUSTER=mlops           # registers RemoteMCPServer ai/freshrss
```

Endpoint on both clusters: `http://freshrss-mcp.feeds.svc.cluster.local:3000/mcp`.

Guarded tools such as `mark_all_as_read` return a `confirm_token` that must be sent back in a second call. To limit the exposed tools, add `FRESHRSS_READ_ONLY`, `FRESHRSS_ALLOW_TOOLS` or `FRESHRSS_DENY_TOOLS` to the server `env` in `gateway.json`.

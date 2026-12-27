#!/bin/sh
# Mint the n8n instance MCP key once and store it in ai/n8n-mcp-token.
# Runs on mlops. n8n is reached through the ClusterMesh Service n8n-mesh.
# A later GET is redacted. This script never calls rotate unless
# N8N_MCP_ROTATE=true (manual task only).
#
# n8n returns the full key exactly once, so a copy is mirrored to SSM
# (SecureString). If the Secret is lost or holds a token n8n rejects, the
# SSM copy is validated and restored instead of demanding a rotate.
set -u

url="${N8N_URL:-http://n8n-mesh.automation.svc.cluster.local:5678}"
ns="${MCP_TOKEN_NS:-ai}"
secret="n8n-mcp-token"
token_file=/var/run/secrets/kubernetes.io/serviceaccount/token
ca=/var/run/secrets/kubernetes.io/serviceaccount/ca.crt
api="https://${KUBERNETES_SERVICE_HOST}:${KUBERNETES_SERVICE_PORT:-443}"

fail() {
  echo "$1"
  exit 1
}

# /healthz is 200 before /rest/* exists. Wait until POST /rest/login is JSON.
echo "waiting for n8n REST API"
i=0
while true; do
  ctype=$(curl -s -D - -o /dev/null -X POST \
    -H 'content-type: application/json' -d '{}' "$url/rest/login" \
    | tr -d '\r' | awk 'tolower($1)=="content-type:" {print tolower($2); exit}') || true
  case "$ctype" in
    application/json*) break ;;
  esac
  i=$((i + 1))
  if [ "$i" -ge 90 ]; then
    fail "n8n /rest/login did not return JSON after 3 minutes"
  fi
  sleep 2
done

if [ -z "${N8N_OWNER_EMAIL:-}" ] || [ -z "${N8N_OWNER_PASSWORD:-}" ]; then
  fail "secret n8n-owner is missing N8N_OWNER_EMAIL or N8N_OWNER_PASSWORD"
fi

email=$(printf '%s' "$N8N_OWNER_EMAIL" | tr -d '\r\n')
password=$(printf '%s' "$N8N_OWNER_PASSWORD" | tr -d '\r\n')
escape() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }

auth="Authorization: Bearer $(cat "$token_file")"

# Confirm mlops will accept the Secret before n8n is asked for a one-time key.
apply_secret() {
  dry="$1"
  value="$2"
  qs="fieldManager=n8n-mcp-token-minter&force=true"
  if [ "$dry" = "1" ]; then
    qs="${qs}&dryRun=All"
  fi
  body=$(printf '%s\n' \
    "apiVersion: v1" \
    "kind: Secret" \
    "metadata:" \
    "  name: ${secret}" \
    "  namespace: ${ns}" \
    "stringData:" \
    "  token: \"${value}\"")
  code=$(curl -s -o /tmp/k8s.json -w '%{http_code}' --cacert "$ca" \
    -H "$auth" -H 'Content-Type: application/apply-patch+yaml' \
    -X PATCH --data-binary "$body" \
    "$api/api/v1/namespaces/${ns}/secrets/${secret}?${qs}") || return 1
  case "$code" in
    200|201) return 0 ;;
  esac
  echo "secret apply HTTP ${code}"
  return 1
}

if ! apply_secret 1 "Bearer dry-run"; then
  fail "dry-run write of ${ns}/${secret} failed; not asking n8n for a key"
fi

echo "logging in"
code=$(curl -s -o /tmp/login.json -w '%{http_code}' -c /tmp/cj \
  -H 'content-type: application/json' \
  --data-raw "{\"emailOrLdapLoginId\":\"$(escape "$email")\",\"password\":\"$(escape "$password")\"}" \
  "$url/rest/login") || true
if [ "$code" != "200" ]; then
  fail "owner login failed (HTTP ${code})"
fi

fetch_key() {
  path="$1"
  method="$2"
  body=""
  n=0
  while [ "$n" -lt 30 ]; do
    body=$(curl -sf -b /tmp/cj -X "$method" "$url$path") && break
    n=$((n + 1))
    sleep 2
  done
  printf '%s' "$body"
}

ssm_param="${MCP_TOKEN_SSM_PARAM:-/homelab/n8n/mcp-token}"

ssm_ready() {
  [ -n "${AWS_ACCESS_KEY_ID:-}" ] || return 1
  [ -n "${AWS_SECRET_ACCESS_KEY:-}" ] || return 1
  command -v aws >/dev/null 2>&1
}

ssm_get() {
  ssm_ready || return 1
  aws ssm get-parameter --name "$ssm_param" --with-decryption \
    --query 'Parameter.Value' --output text 2>/dev/null
}

# Standard parameters keep only 100 versions, so never write an identical value.
ssm_put() {
  ssm_ready || return 1
  [ "$(ssm_get)" = "$1" ] && return 0
  f=$(mktemp) || return 1
  printf '%s' "$1" >"$f"
  aws ssm put-parameter --name "$ssm_param" --type SecureString --overwrite \
    --value "file://$f" >/dev/null 2>&1
  rc=$?
  rm -f "$f"
  return $rc
}

mirror_key() {
  if ssm_ready; then
    if ssm_put "$1"; then
      echo "mirrored the MCP token to ${ssm_param}"
    else
      echo "WARNING: could not mirror the MCP token to ${ssm_param}"
    fi
  else
    echo "WARNING: no AWS credentials; ${ssm_param} not updated"
  fi
}

strip_bearer() {
  printf '%s' "$1" | sed 's/^[Bb]earer[[:space:]]*//'
}

# Bare token in, MCP HTTP status out: 200 confirms the token works, 401 that it
# is rejected, 403 that MCP is disabled instance-wide. Anything else means the
# answer is unknown and the caller must not act on it.
#
# A real initialize handshake is required. Posting '{}' returns 400
# "Parse error: Invalid JSON-RPC message" even with a valid token, so a
# not-401/403 test would accept an unparsed request as proof of validity.
mcp_init_body='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"mint-mcp-token","version":"1"}}}'

probe_token() {
  n=0
  while [ "$n" -lt 3 ]; do
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 \
      -H "Authorization: Bearer $1" -H 'content-type: application/json' \
      -H 'accept: application/json, text/event-stream' \
      --data-raw "$mcp_init_body" "$url/mcp-server/http") || code=000
    case "$code" in
      200|401|403) printf '%s' "$code"; return 0 ;;
    esac
    n=$((n + 1))
    sleep 3
  done
  printf '%s' "${code:-000}"
}

mcp_disabled() {
  fail "n8n refused MCP: access is disabled instance-wide. Set N8N_MCP_MANAGED_BY_ENV=true and N8N_MCP_ACCESS_ENABLED=true on the n8n deployment (mcp.access.enabled in the n8n settings table)."
}

if [ "${N8N_MCP_ROTATE:-}" = "true" ]; then
  echo "rotating MCP key"
  raw=$(fetch_key /rest/mcp/api-key/rotate POST)
else
  raw=$(fetch_key /rest/mcp/api-key GET)
fi
[ -n "$raw" ] || fail "MCP api-key request failed"
key=$(printf '%s' "$raw" | sed -n 's/.*"apiKey"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
case "$key" in
  "") fail "response had no apiKey" ;;
  *\"*|*\\*) fail "apiKey is not safe to store" ;;
esac

store_key() {
  n=0
  while [ "$n" -lt 5 ]; do
    if apply_secret 0 "Bearer ${key}"; then
      return 0
    fi
    n=$((n + 1))
    sleep 2
  done
  return 1
}

if [ "${N8N_MCP_ROTATE:-}" = "true" ]; then
  case "$key" in
    *\**) fail "rotate returned a redacted key" ;;
  esac
  store_key || fail "rotated the MCP key but writing ${ns}/${secret} failed"
  echo "stored a rotated MCP token in ${ns}/${secret}"
  mirror_key "$key"
  exit 0
fi

case "$key" in
  *\**)
    code=$(curl -s -o /tmp/existing.json -w '%{http_code}' --cacert "$ca" \
      -H "$auth" "$api/api/v1/namespaces/${ns}/secrets/${secret}") || fail "reading ${ns}/${secret} failed"
    case "$code" in
      200|404) ;;
      *) fail "reading ${ns}/${secret} failed (HTTP ${code})" ;;
    esac

    stored=""
    if [ "$code" = "200" ]; then
      b64=$(sed -n 's/.*"token"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' /tmp/existing.json)
      if [ -n "$b64" ]; then
        stored=$(strip_bearer "$(printf '%s' "$b64" | base64 -d 2>/dev/null || true)")
      fi
    fi

    if [ -n "$stored" ]; then
      verdict=$(probe_token "$stored")
      case "$verdict" in
        200)
          echo "MCP key already exists; leaving ${ns}/${secret} unchanged"
          mirror_key "$stored"
          exit 0
          ;;
        403) mcp_disabled ;;
        401) echo "${ns}/${secret} holds a token n8n rejects; trying ${ssm_param}" ;;
        *) fail "could not verify the token in ${ns}/${secret} (HTTP ${verdict}); leaving it and ${ssm_param} untouched" ;;
      esac
    else
      echo "${ns}/${secret} has no usable token; trying ${ssm_param}"
    fi

    recovered=$(strip_bearer "$(ssm_get || true)")
    case "$recovered" in
      ""|None) fail "n8n already has an MCP key, ${ns}/${secret} is unusable and ${ssm_param} holds nothing. Run task platform:ai:n8n:mcp-token:rotate" ;;
    esac

    verdict=$(probe_token "$recovered")
    case "$verdict" in
      200) ;;
      403) mcp_disabled ;;
      401) fail "both ${ns}/${secret} and ${ssm_param} hold tokens n8n rejects. Run task platform:ai:n8n:mcp-token:rotate" ;;
      *) fail "could not verify the ${ssm_param} copy (HTTP ${verdict}); refusing to write an unverified token to ${ns}/${secret}" ;;
    esac

    key="$recovered"
    store_key || fail "recovered the MCP token from ${ssm_param} but writing ${ns}/${secret} failed"
    echo "recovered the MCP token from ${ssm_param} into ${ns}/${secret}"
    exit 0
    ;;
esac

store_key || fail "n8n issued a new MCP key but writing ${ns}/${secret} failed. Run task platform:ai:n8n:mcp-token:rotate"
echo "stored a new MCP token in ${ns}/${secret}"
mirror_key "$key"

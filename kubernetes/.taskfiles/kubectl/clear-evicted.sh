#!/usr/bin/env bash
# Delete Evicted pods from a cluster.
# Usage: clear-evicted.sh <kubeconfig> [namespace] [dry-run]
set -euo pipefail

kubeconfig="${1:?usage: clear-evicted.sh <kubeconfig> [namespace] [dry-run]}"
namespace="${2:-}"
dry_run="${3:-false}"

export KUBECONFIG="$kubeconfig"

if [ -n "$namespace" ]; then
  scope=(-n "$namespace")
  scope_label="namespace $namespace"
else
  scope=(--all-namespaces)
  scope_label="all namespaces"
fi

list="$(mktemp)"
trap 'rm -f "$list"' EXIT

kubectl get pods "${scope[@]}" \
  --field-selector=status.phase=Failed \
  --no-headers \
  -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name,REASON:.status.reason \
  2>/dev/null | awk '$3 == "Evicted" { print $1, $2 }' > "$list"

count="$(wc -l < "$list" | tr -d ' ')"
if [ "$count" -eq 0 ]; then
  echo "clear-evicted: no evicted pods in $scope_label"
  exit 0
fi

echo "clear-evicted: $count evicted pod(s) in $scope_label"
awk '{ printf "  %s/%s\n", $1, $2 }' "$list"

if [ "$dry_run" = "true" ]; then
  echo "clear-evicted: dry run, nothing deleted"
  exit 0
fi

cut -d' ' -f1 "$list" | sort -u | while read -r ns; do
  awk -v ns="$ns" '$1 == ns { print $2 }' "$list" \
    | xargs kubectl delete pod -n "$ns" --wait=false
done

#!/usr/bin/env bash
# Delete Evicted or Completed pods from a cluster.
# Usage: clear.sh <evicted|completed> <kubeconfig> [namespace] [dry-run]
set -euo pipefail

usage='usage: clear.sh <evicted|completed> <kubeconfig> [namespace] [dry-run]'
if [ "$#" -lt 2 ]; then
  echo "$usage" >&2
  exit 1
fi
kind="$1"
kubeconfig="$2"
namespace="${3:-}"
dry_run="${4:-false}"

case "$kind" in
  evicted|completed) ;;
  *)
    echo "clear.sh: status must be evicted or completed, got: $kind" >&2
    exit 1
    ;;
esac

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

if [ "$kind" = "evicted" ]; then
  kubectl get pods "${scope[@]}" \
    --field-selector=status.phase=Failed \
    --no-headers \
    -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name,REASON:.status.reason \
    2>/dev/null | awk '$3 == "Evicted" { print $1, $2 }' > "$list"
else
  kubectl get pods "${scope[@]}" \
    --field-selector=status.phase=Succeeded \
    --no-headers \
    -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name \
    2>/dev/null | awk 'NF >= 2 { print $1, $2 }' > "$list"
fi

count="$(wc -l < "$list" | tr -d ' ')"
if [ "$count" -eq 0 ]; then
  echo "clear.sh: no $kind pods in $scope_label"
  exit 0
fi

echo "clear.sh: $count $kind pod(s) in $scope_label"
awk '{ printf "  %s/%s\n", $1, $2 }' "$list"

if [ "$dry_run" = "true" ]; then
  echo "clear.sh: dry run, nothing deleted"
  exit 0
fi

cut -d' ' -f1 "$list" | sort -u | while read -r ns; do
  awk -v ns="$ns" '$1 == ns { print $2 }' "$list" \
    | xargs kubectl delete pod -n "$ns" --wait=false
done

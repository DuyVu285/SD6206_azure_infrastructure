#!/usr/bin/env bash
set -euo pipefail

: "${APP_SHA:?APP_SHA is required}"
: "${ACR_NAME:?ACR_NAME is required}"
: "${AKS_NAME:?AKS_NAME is required}"
: "${AZURE_RESOURCE_GROUP:?AZURE_RESOURCE_GROUP is required}"

if [[ ! $APP_SHA =~ ^[0-9a-f]{40}$ ]]; then
  printf 'Expected a full Git commit SHA.\n' >&2
  exit 1
fi

namespace=msa-azure
work_dir=$(mktemp -d)
forward_pid=''
cleanup() {
  if [[ -n $forward_pid ]]; then
    kill "$forward_pid" 2>/dev/null || true
    wait "$forward_pid" 2>/dev/null || true
  fi
  rm -f -- "$work_dir/kubeconfig" "$work_dir/manifests.yaml" "$work_dir/forward.log" \
    "$work_dir/kubectl" "$work_dir/kubelogin"
  rmdir -- "$work_dir"
}
trap cleanup EXIT

export KUBECONFIG="$work_dir/kubeconfig"
registry=$(az acr show --name "$ACR_NAME" --resource-group "$AZURE_RESOURCE_GROUP" --query loginServer -o tsv)
if [[ ! $registry =~ ^[a-z0-9.-]+$ ]]; then
  printf 'ACR did not return a usable login server.\n' >&2
  exit 1
fi

cluster_version=$(az aks show --resource-group "$AZURE_RESOURCE_GROUP" --name "$AKS_NAME" \
  --query currentKubernetesVersion -o tsv)
az aks install-cli --client-version "v$cluster_version" \
  --install-location "$work_dir/kubectl" --kubelogin-install-location "$work_dir/kubelogin"
export PATH="$work_dir:$PATH"

kubectl kustomize deploy/aks \
  | sed -E "s#^( *(- )?image: )todo-(backend|frontend)\$#\1$registry/todo/\3:$APP_SHA#" \
  > "$work_dir/manifests.yaml"
for component in backend frontend; do
  if ! grep -Fq "image: $registry/todo/$component:$APP_SHA" "$work_dir/manifests.yaml"; then
    printf 'Rendered manifest is missing the %s release image.\n' "$component" >&2
    exit 1
  fi
done

az aks get-credentials --resource-group "$AZURE_RESOURCE_GROUP" --name "$AKS_NAME" \
  --file "$KUBECONFIG" --format exec
kubelogin convert-kubeconfig -l azurecli

printf 'Deploying app %s from ops revision %s.\n' "$APP_SHA" "$(git rev-parse HEAD)"
kubectl -n "$namespace" apply -f "$work_dir/manifests.yaml"
kubectl -n "$namespace" rollout status statefulset/mongo --timeout=5m
kubectl -n "$namespace" rollout status deployment/backend --timeout=5m
kubectl -n "$namespace" rollout status deployment/frontend --timeout=5m
kubectl -n "$namespace" get pods,services,pvc

kubectl -n "$namespace" port-forward --address 127.0.0.1 service/frontend :8080 > "$work_dir/forward.log" 2>&1 &
forward_pid=$!
for ((attempt = 1; attempt <= 15; attempt++)); do
  port=$(sed -nE 's/^Forwarding from 127\.0\.0\.1:([0-9]+) -> .*/\1/p' "$work_dir/forward.log")
  if [[ -n $port ]] \
    && curl -fsS --max-time 3 "http://127.0.0.1:$port/healthz" >/dev/null \
    && curl -fsS --max-time 3 "http://127.0.0.1:$port/api" \
      | python3 -c 'import json, sys; body = json.load(sys.stdin); sys.exit(0 if body.get("success") is True and isinstance(body.get("data"), list) else 1)'; then
    printf 'AKS smoke check passed for app release %s.\n' "$APP_SHA"
    exit 0
  fi
  if ! kill -0 "$forward_pid" 2>/dev/null; then
    break
  fi
  sleep 2
done

printf 'AKS smoke check failed for app release %s.\n' "$APP_SHA" >&2
cat "$work_dir/forward.log" >&2
exit 1

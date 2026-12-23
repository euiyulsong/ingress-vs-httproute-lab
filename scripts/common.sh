#!/usr/bin/env bash
# Shared helpers. One data plane (Traefik) serves both the Ingress and the Gateway API routes.
set -euo pipefail
LAB_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export LAB_ROOT
TRAEFIK_HOST="traefik.traefik.svc.cluster.local"   # Service exposes port 80 (-> Traefik web entrypoint)

ensure_client() {  # in-cluster curl pod; every request goes through the Traefik Service like a real client
  if ! kubectl -n lab get pod gwclient >/dev/null 2>&1; then
    kubectl -n lab run gwclient --image=curlimages/curl:8.11.1 --restart=Never -- sleep infinity >/dev/null
  fi
  kubectl -n lab wait --for=condition=Ready pod/gwclient --timeout=120s >/dev/null
}
gw_curl() { kubectl -n lab exec gwclient -- curl -s --max-time 10 "$@"; }

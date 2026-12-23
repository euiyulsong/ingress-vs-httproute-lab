#!/usr/bin/env bash
# Full run on a kind cluster named 'ingvsgw' (see kind-config.yaml). Result: results/*.csv, results/SUMMARY.md
set -euo pipefail
cd "$(dirname "$0")/.."
kind create cluster --config kind-config.yaml --wait 180s || true
kubectl apply -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.6.1/standard-install.yaml >/dev/null
kubectl apply -f manifests/backends/backends.yaml -f manifests/backends/other.yaml >/dev/null
scripts/install-traefik.sh
kubectl apply -f manifests/ingress/ -f manifests/gateway/ >/dev/null
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml >/dev/null
kubectl -n kube-system patch deploy metrics-server --type=json -p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]' >/dev/null
sleep 20
tests/functional.sh > results/functional.log 2>&1
for r in 1 2 3; do scripts/bench.sh >/dev/null 2>&1; mv results/propagation.csv results/propagation-run$r.csv; done
python3 scripts/summarize.py

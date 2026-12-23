#!/usr/bin/env bash
# Ingress vs HTTPRoute control-plane latency (same Traefik data plane for both).
#   P1  path change on an existing route: patch -> new path answers 200        (10 trials each)
#   P2  new route creation: apply -> first 200 for the new host                 (10 trials each)
# Method: host records t0 (date +%s%N) right before the kubectl call; an in-cluster python poller
# records the 200 timestamp (same kernel clock). Output: results/propagation.csv
set -uo pipefail
LAB_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$LAB_ROOT/scripts/common.sh"
set +e
OUT="$LAB_ROOT/results/propagation.csv"; echo "test,api,trial,ms" > "$OUT"
ensure_client
kubectl -n lab delete pod poller --now --ignore-not-found >/dev/null 2>&1
kubectl -n lab run poller --image=python:3.12-alpine --restart=Never --command -- sh -c "sleep 3600" >/dev/null
kubectl -n lab wait --for=condition=Ready pod/poller --timeout=180s >/dev/null
kubectl -n lab cp "$LAB_ROOT/scripts/poller.py" poller:/poller.py
kubectl -n lab exec poller -- sh -c "rm -f /tmp/target /tmp/log"
kubectl -n lab exec poller -- sh -c "nohup python3 -u /poller.py $TRAEFIK_HOST >/tmp/poller.out 2>&1 &"

wait_log() { # id -> prints ts200 (ns) or empty after ~60 s
  for _ in $(seq 300); do
    l=$(kubectl -n lab exec poller -- sh -c "grep '^$1,' /tmp/log 2>/dev/null" 2>/dev/null)
    [[ -n "$l" ]] && { echo "${l#*,}"; return; }; sleep 0.2
  done
}
ms() { echo $(( ($2 - $1) / 1000000 )); }
pt() { kubectl -n lab exec poller -- sh -c "echo '$1 $2 $3' > /tmp/target"; }   # arm poller (before t0)

# ---- P1: path change on an existing route
kubectl -n lab patch ingress prop-ing --type=json -p='[{"op":"replace","path":"/spec/rules/0/http/paths/0/path","value":"/p0"}]' >/dev/null
kubectl -n lab patch httproute prop-gw --type=json -p='[{"op":"replace","path":"/spec/rules/0/matches/0/path/value","value":"/p0"}]' >/dev/null
sleep 3
for i in $(seq 1 10); do
  pt "ing1-$i" prop.ing.lab.test "/p$i"; sleep 0.5; t0=$(date +%s%N)
  kubectl -n lab patch ingress prop-ing --type=json -p="[{\"op\":\"replace\",\"path\":\"/spec/rules/0/http/paths/0/path\",\"value\":\"/p$i\"}]" >/dev/null
  echo "P1,Ingress,$i,$(ms $t0 "$(wait_log ing1-$i)")" >> "$OUT"
  pt "gw1-$i" prop.gw.lab.test "/p$i"; sleep 0.5; t0=$(date +%s%N)
  kubectl -n lab patch httproute prop-gw --type=json -p="[{\"op\":\"replace\",\"path\":\"/spec/rules/0/matches/0/path/value\",\"value\":\"/p$i\"}]" >/dev/null
  echo "P1,HTTPRoute,$i,$(ms $t0 "$(wait_log gw1-$i)")" >> "$OUT"
done

# ---- P2: create a new route for a brand-new host
for i in $(seq 1 10); do
  pt "ing2-$i" "n$i.ing.lab.test" "/"; sleep 0.5; t0=$(date +%s%N)
  kubectl -n lab apply -f - >/dev/null <<EOF2
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata: {name: new-ing-$i, namespace: lab}
spec:
  ingressClassName: traefik
  rules:
    - host: n$i.ing.lab.test
      http:
        paths: [{path: /, pathType: Prefix, backend: {service: {name: app-v1, port: {number: 80}}}}]
EOF2
  echo "P2,Ingress,$i,$(ms $t0 "$(wait_log ing2-$i)")" >> "$OUT"
  kubectl -n lab delete ingress new-ing-$i --wait=false >/dev/null

  pt "gw2-$i" "n$i.gw.lab.test" "/"; sleep 0.5; t0=$(date +%s%N)
  kubectl -n lab apply -f - >/dev/null <<EOF2
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata: {name: new-gw-$i, namespace: lab}
spec:
  parentRefs: [{name: lab-gw, namespace: lab}]
  hostnames: ["n$i.gw.lab.test"]
  rules: [{matches: [{path: {type: PathPrefix, value: /}}], backendRefs: [{name: app-v1, port: 80}]}]
EOF2
  echo "P2,HTTPRoute,$i,$(ms $t0 "$(wait_log gw2-$i)")" >> "$OUT"
  kubectl -n lab delete httproute new-gw-$i --wait=false >/dev/null
done
kubectl -n lab delete pod poller --now >/dev/null 2>&1
echo "bench done -> $OUT"

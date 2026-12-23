#!/usr/bin/env bash
# Functional comparison: the same routing intents expressed with Ingress and with Gateway API HTTPRoute.
# Output: results/functional.csv  (id,api,feature,standard,result,detail)
#   standard: yes = in the core spec, vendor = needs a Traefik-specific object, no = not expressible in the spec
#   result:   PASS (behaves as expected) | FAIL | N/A (cannot be expressed) | OBS (observed behaviour, no expectation)
set -uo pipefail
source "$(dirname "$0")/../scripts/common.sh"
set +e
OUT="$LAB_ROOT/results/functional.csv"; echo 'id,api,feature,standard,result,detail' > "$OUT"
ensure_client
row() { # id api feature standard result detail
  local d=${6//\"/\'}
  printf '%-4s %-9s %-34s %-8s %-6s %s\n' "$1" "$2" "$3" "$4" "$5" "$d"
  echo "$1,$2,\"$3\",$4,$5,\"$d\"" >> "$OUT"
}
pass() { [[ "$1" == 1 ]] && echo PASS || echo FAIL; }
hostname_of() { grep -o '"HOSTNAME":"[^"]*"' | head -1 | sed 's/"HOSTNAME":"//; s/"$//'; }
req() { gw_curl -H "Host: $1" "http://$TRAEFIK_HOST$2" "${@:3}"; }   # req <host> <path> [curl args]

# ---------- Ingress ----------
r=$(req basic.ing.lab.test /)
row I1 Ingress "host routing" yes "$(pass $([[ $r == *'"HOSTNAME":"app-v1-'* ]] && echo 1 || echo 0))" "$(echo "$r" | hostname_of)"

r=$(req paths.ing.lab.test /exact); row I2a Ingress "pathType Exact /exact" yes "$(pass $([[ $r == *'"HOSTNAME":"api-'* ]] && echo 1 || echo 0))" "$(echo "$r" | hostname_of)"
r=$(req paths.ing.lab.test /api/x); row I2b Ingress "pathType Prefix /api" yes "$(pass $([[ $r == *'"HOSTNAME":"api-'* ]] && echo 1 || echo 0))" "$(echo "$r" | hostname_of)"
r=$(req paths-prio.ing.lab.test /exact); row I2d Ingress "Exact /exact + router.priority annotation" vendor "$(pass $([[ $r == *'"HOSTNAME":"api-'* ]] && echo 1 || echo 0))" "$(echo "$r" | hostname_of)"
r=$(req paths.ing.lab.test /exact/more); row I2c Ingress "Exact does not match /exact/more" yes "$(pass $([[ $r == *'"HOSTNAME":"app-v1-'* ]] && echo 1 || echo 0))" "$(echo "$r" | hostname_of)"

r=$(req rewrite.ing.lab.test /old/foo)
row I4 Ingress "path rewrite /old/foo->/foo (Traefik Middleware)" vendor "$(pass $([[ $r == *'"originalUrl":"/foo"'* ]] && echo 1 || echo 0))" "$(echo "$r" | grep -o '"originalUrl":"[^"]*"' | head -1)"

loc=$(gw_curl -o /dev/null -w '%{http_code} %{redirect_url}' -H "Host: redirect.ing.lab.test" "http://$TRAEFIK_HOST/moved/x")
row I5 Ingress "redirect 301 /moved/x->basic/x (Traefik Middleware)" vendor "$(pass $([[ $loc == '301 http://basic.ing.lab.test/x' ]] && echo 1 || echo 0))" "$loc"

code=$(req xns.ing.lab.test / -o /dev/null -w '%{http_code}')
row I6 Ingress "cross-namespace backend (team-b-svc)" no "$(pass $([[ $code != 200 ]] && echo 1 || echo 0))" "expected: not served; http=$code"

r=$(req other.ing.lab.test /)
row I7 Ingress "host claimed from namespace 'other'" no OBS "served by other-svc (any namespace can claim a host): $(echo "$r" | hostname_of)"

row I3 Ingress "header match x-canary" no N/A "not in Ingress spec"
row I8 Ingress "weighted traffic split" no N/A "not in Ingress spec"
row I9 Ingress "request mirroring" no N/A "not in Ingress spec"

# ---------- Gateway API HTTPRoute ----------
r=$(req basic.gw.lab.test /)
row G1 HTTPRoute "host routing" yes "$(pass $([[ $r == *'"HOSTNAME":"app-v1-'* ]] && echo 1 || echo 0))" "$(echo "$r" | hostname_of)"

r=$(req paths.gw.lab.test /exact); row G2a HTTPRoute "PathType Exact /exact" yes "$(pass $([[ $r == *'"HOSTNAME":"api-'* ]] && echo 1 || echo 0))" "$(echo "$r" | hostname_of)"
r=$(req paths.gw.lab.test /api/x); row G2b HTTPRoute "PathType PathPrefix /api" yes "$(pass $([[ $r == *'"HOSTNAME":"api-'* ]] && echo 1 || echo 0))" "$(echo "$r" | hostname_of)"
r=$(req paths.gw.lab.test /exact/more); row G2c HTTPRoute "Exact does not match /exact/more" yes "$(pass $([[ $r == *'"HOSTNAME":"app-v1-'* ]] && echo 1 || echo 0))" "$(echo "$r" | hostname_of)"

r=$(req match.gw.lab.test / -H "x-canary: 1"); row G3 HTTPRoute "header match x-canary=1 -> app-v2" yes "$(pass $([[ $r == *'"HOSTNAME":"app-v2-'* ]] && echo 1 || echo 0))" "$(echo "$r" | hostname_of)"

v2=$(kubectl -n lab exec gwclient -- sh -c "for i in \$(seq 500); do curl -s -m 10 -H 'Host: split.gw.lab.test' http://$TRAEFIK_HOST/ | grep -o 'HOSTNAME\":\"app-v2-'; done | wc -l")
ratio=$(awk -v n=$v2 'BEGIN{printf "%.3f", n/500}')
row G4 HTTPRoute "weighted split 80/20 (500 req, +-5pp)" yes "$(pass $(awk -v r=$ratio 'BEGIN{print (r>=0.15 && r<=0.25)?1:0}'))" "app-v2 ratio=$ratio"

tag="mirror-$RANDOM$RANDOM"; r=$(req mirror.gw.lab.test "/$tag"); sleep 2
seen=$(kubectl -n lab logs -l app=shadow --since=2m 2>/dev/null | grep -c "$tag")
row G5 HTTPRoute "request mirroring -> shadow" yes "$(pass $([[ $r == *'app-v1-'* && $seen -ge 1 ]] && echo 1 || echo 0))" "shadow_log_hits=$seen"

r=$(req rewrite.gw.lab.test /old/foo)
row G6 HTTPRoute "path rewrite /old/foo->/foo (URLRewrite)" yes "$(pass $([[ $r == *'"originalUrl":"/foo"'* ]] && echo 1 || echo 0))" "$(echo "$r" | grep -o '"originalUrl":"[^"]*"' | head -1)"

loc=$(gw_curl -o /dev/null -w '%{http_code} %{redirect_url}' -H "Host: redirect.gw.lab.test" "http://$TRAEFIK_HOST/moved/x")
ok=0; [[ $loc == "301 http://basic.gw.lab.test/x" || $loc == "301 http://basic.gw.lab.test:80/x" ]] && ok=1
row G7 HTTPRoute "redirect 301 /moved/x->basic/x (RequestRedirect)" yes "$(pass $ok)" "$loc"

r=$(req xns.gw.lab.test /); row G8 HTTPRoute "cross-namespace backend + ReferenceGrant" yes "$(pass $([[ $r == *'"HOSTNAME":"team-b-svc-'* ]] && echo 1 || echo 0))" "$(echo "$r" | hostname_of)"

code=$(req strict.gw.lab.test / -o /dev/null -w '%{http_code}')
acc=$(kubectl -n other get httproute g9-strict -o jsonpath='{.status.parents[0].conditions[?(@.type=="Accepted")].reason}' 2>/dev/null)
row G9 HTTPRoute "route from 'other' to gateway allowing Same-ns only" yes "$(pass $([[ $code != 200 && $acc == NotAllowedByListeners ]] && echo 1 || echo 0))" "http=$code Accepted reason=$acc"

echo "----"; echo "results: $OUT"

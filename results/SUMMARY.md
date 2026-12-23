# 자동 생성 요약 (scripts/summarize.py)

## 1. 기능 비교 (같은 Traefik 데이터 플레인)

| 기능 | Ingress 결과 | Ingress 표준 여부 | HTTPRoute 결과 | HTTPRoute 표준 여부 |
|---|---|---|---|---|
| 호스트 기반 라우팅 | PASS | yes | PASS | yes |
| 경로 Exact 매칭 (/exact) | FAIL | yes | PASS | yes |
| 경로 Prefix 매칭 (/api) | PASS | yes | PASS | yes |
| Exact가 하위 경로에 매칭되지 않음 | PASS | yes | PASS | yes |
| Exact + Traefik 우선순위 annotation | PASS | vendor | - | - |
| 헤더 매칭 | N/A | no | PASS | yes |
| 가중치 트래픽 분산 80/20 | N/A | no | PASS | yes |
| 요청 미러링 | N/A | no | PASS | yes |
| 경로 리라이트 /old → / | PASS | vendor | PASS | yes |
| 301 리다이렉트 | PASS | vendor | PASS | yes |
| 다른 namespace의 backend 참조 | PASS | no | PASS | yes |
| 다른 namespace에서 호스트 선점 | OBS | no | PASS | yes |

세부 값 (detail):

- `I1` host routing → **PASS** — app-v1-66bb98f969-sqmhc
- `I2a` pathType Exact /exact → **FAIL** — app-v1-66bb98f969-wbvrp
- `I2b` pathType Prefix /api → **PASS** — api-5f85dbcf85-hlxhp
- `I2d` Exact /exact + router.priority annotation → **PASS** — api-5f85dbcf85-tmr77
- `I2c` Exact does not match /exact/more → **PASS** — app-v1-66bb98f969-sqmhc
- `I4` path rewrite /old/foo->/foo (Traefik Middleware) → **PASS** — 'originalUrl':'/foo'
- `I5` redirect 301 /moved/x->basic/x (Traefik Middleware) → **PASS** — 301 http://basic.ing.lab.test/x
- `I6` cross-namespace backend (team-b-svc) → **PASS** — expected: not served; http=404
- `I7` host claimed from namespace 'other' → **OBS** — served by other-svc (any namespace can claim a host): other-svc-6f6f5f9cb-whb7z
- `I3` header match x-canary → **N/A** — not in Ingress spec
- `I8` weighted traffic split → **N/A** — not in Ingress spec
- `I9` request mirroring → **N/A** — not in Ingress spec
- `G1` host routing → **PASS** — app-v1-66bb98f969-sqmhc
- `G2a` PathType Exact /exact → **PASS** — api-5f85dbcf85-hlxhp
- `G2b` PathType PathPrefix /api → **PASS** — api-5f85dbcf85-hlxhp
- `G2c` Exact does not match /exact/more → **PASS** — app-v1-66bb98f969-wbvrp
- `G3` header match x-canary=1 -> app-v2 → **PASS** — app-v2-599dffb8cf-pl64h
- `G4` weighted split 80/20 (500 req, +-5pp) → **PASS** — app-v2 ratio=0.200
- `G5` request mirroring -> shadow → **PASS** — shadow_log_hits=1
- `G6` path rewrite /old/foo->/foo (URLRewrite) → **PASS** — 'originalUrl':'/foo'
- `G7` redirect 301 /moved/x->basic/x (RequestRedirect) → **PASS** — 301 http://basic.gw.lab.test/x
- `G8` cross-namespace backend + ReferenceGrant → **PASS** — team-b-svc-77b74dc84b-xtc9j
- `G9` route from 'other' to gateway allowing Same-ns only → **PASS** — http=404 Accepted reason=NotAllowedByListeners

## 2. 설정 반영 지연 (3회 실행 × 10 trial, 단위 ms)

| 시나리오 | API | 중앙값 | 최소 | 최대 | 샘플 수 |
|---|---|---|---|---|---|
| 기존 경로 변경 (패치) | Ingress | 254 | 128 | 2103 | 30 |
| 기존 경로 변경 (패치) | HTTPRoute | 248 | 133 | 1958 | 30 |
| 새 라우트 생성 → 첫 200 | Ingress | 1767 | 134 | 2066 | 30 |
| 새 라우트 생성 → 첫 200 | HTTPRoute | 288 | 144 | 631 | 30 |

## 3. 같은 의도를 표현하는 설정 크기

| 의도 | Ingress 줄 수 (오브젝트 포함) | HTTPRoute 줄 수 | Ingress에서 필요한 Traefik 전용 리소스/annotation |
|---|---|---|---|
| 기본 호스트 라우팅 | 12 | 9 | 없음 |
| Exact + Prefix 경로 | 13 | 13 | 없음 (단, Exact 우선순위 문제 → I2d는 annotation 필요) |
| 경로 리라이트 | 22 | 13 | Middleware(stripPrefix) + annotation |
| 301 리다이렉트 | 23 | 15 | Middleware(redirectRegex) + annotation |


# Ingress vs Gateway API (HTTPRoute) 실험 — Kubernetes 기준

같은 Kubernetes 클러스터, **같은 데이터 플레인(Traefik 1개)** 위에서 **Ingress**와 **Gateway API + HTTPRoute**로 같은 라우팅 의도를 구현해 보고, 표현력, 동작 차이, 설정 반영 속도, 설정 크기를 비교했습니다. API만 바뀌도록 설계해서 차이가 구현체가 아니라 **API 자체**에서 나오도록 했습니다.

## 1. 결론 요약

- **표준 기능 범위가 가장 큰 차이입니다.** 헤더 매칭, 가중치 분산, 요청 미러링은 Ingress 스펙에 없어서 HTTPRoute로만 가능했습니다. 리라이트와 리다이렉트도 Ingress는 Traefik 전용 Middleware와 annotation이 필요했습니다. 표준 HTTPRoute는 같은 기능을 `URLRewrite`, `RequestRedirect` 필터로 표현합니다.
- **같은 의도의 설정 크기는 HTTPRoute가 작거나 같았습니다.** 리라이트는 22줄 → 13줄, 301 리다이렉트는 23줄 → 15줄입니다. Ingress는 Middleware 오브젝트를 따로 만들어야 했기 때문입니다.
- **경로 매칭 우선순위 차이가 실제로 문제가 됐습니다.** 같은 Ingress 안에서 `pathType: Exact /exact`가 `Prefix /`에 밀렸습니다(FAIL). Gateway API는 Exact가 Prefix보다 우선한다는 규칙을 스펙에 정의하고 있어서 HTTPRoute에서는 통과했습니다. Ingress에서 해결하려면 Traefik 전용 `router.priority` annotation이 필요했습니다.
- **새 라우트가 반영되는 속도는 Ingress가 느렸습니다.** 새 호스트를 만들어 첫 200을 받기까지 Ingress 중앙값은 1,767 ms, HTTPRoute는 288 ms였습니다(30회, 3회 실행으로 재현). 기존 경로를 바꾸는 경우는 두 API 모두 약 250 ms로 같았습니다.
- **네임스페이스 권한 모델이 다릅니다.** Ingress는 어느 namespace에서든 호스트를 선점할 수 있었습니다. HTTPRoute는 Gateway의 `allowedRoutes`로 허용되지 않은 namespace의 라우트를 거부했습니다(플랫폼 팀이 Gateway를, 앱 팀이 라우트를 소유하는 모델).
- **Ingress의 오류는 상태로 보이지 않고 컨트롤러 로그에만 남았습니다.** 없는 Service를 참조한 Ingress는 로그에 `Cannot create service`만 찍혔습니다. HTTPRoute는 `Accepted`, `ResolvedRefs` 같은 조건으로 상태를 보고합니다.

## 2. 배경: Ingress와 Gateway API

| 구분 | Ingress (`networking.k8s.io/v1`) | Gateway API (`GatewayClass`, `Gateway`, `HTTPRoute`) |
|---|---|---|
| 상태 | 동결 상태, 새 기능 추가 안 함 | 현재 표준으로 발전 중 (이 실험: CRD v1.6.1) |
| 역할 분리 | 없음: 한 오브젝트에 모든 것이 섞임 | 인프라(GatewayClass), 플랫폼(Gateway), 앱(HTTPRoute)으로 분리 |
| 매칭 | host, path(Prefix/Exact/ImplementationSpecific) | host, path, header, query, method |
| 트래픽 분산, 미러링, 리라이트, 리다이렉트 | **스펙에 없음** → 컨트롤러 annotation 또는 전용 CRD | 표준 필터와 `backendRefs weight` |
| 교차 namespace 백엔드 | **불가** (같은 namespace의 Service만) | `ReferenceGrant`로 명시적 허용 |
| 라우트 허용 제어 | 없음 | Gateway의 `allowedRoutes` |
| 상태 보고 | `status.loadBalancer`만 | parent별 `Accepted`, `ResolvedRefs` 등 조건 |
| 이식성 | annotation이 컨트롤러마다 달라 낮음 | 스펙 기반이라 구현체 간 이식이 쉬움 |

## 3. 아키텍처

```mermaid
flowchart LR
  subgraph Client["클라이언트 (클러스터 내부)"]
    C1["gwclient: curl 기능 검증"]
    C2["poller: python 반영 지연 측정"]
  end
  subgraph Ctrl["Kubernetes API"]
    ING["Ingress (ingressClassName: traefik)"]
    MW["Traefik Middleware (annotation으로 연결)"]
    GW["Gateway lab/lab-gw (allowedRoutes: All)<br/>Gateway lab/strict-gw (allowedRoutes: Same)"]
    HR["HTTPRoute g1–g9 + ReferenceGrant"]
  end
  subgraph DP["데이터 플레인 (Traefik 1개가 두 API를 모두 처리)"]
    TR["Traefik Deployment<br/>Ingress provider + Gateway API provider"]
  end
  subgraph BE["백엔드 echo-server (2 replicas씩)"]
    A1["app-v1"] ~~~ A2["app-v2"] ~~~ AP["api"] ~~~ SH["shadow (미러 수신)"]
    TB["team-b-svc (team-b ns)"]
    OS["other-svc (other ns)"]
  end
  C1 & C2 -->|"Host 헤더로 라우팅"| TR
  ING --> TR
  MW -.-> TR
  GW --> TR
  HR -.parentRefs.-> GW
  TR --> A1 & A2 & AP & SH & TB & OS
```

핵심 설계는 **Traefik 하나가 두 API를 모두 처리**한다는 점입니다. 데이터 플레인이 같으므로 결과 차이는 API와 컨트롤러 처리 경로에서만 나옵니다. 같은 백엔드와 같은 클라이언트를 쓰고 호스트 이름만 `*.ing.lab.test`와 `*.gw.lab.test`로 나눴습니다.

## 4. 실험 계획

### 4.1 가설

| ID | 가설 | 검증 | 결과 |
|---|---|---|---|
| H1 | Ingress는 표준 스펙만으로 기본 라우팅을 표현할 수 있다 | I1, I2 | **부분 지지**: 호스트와 Prefix는 통과. Exact는 우선순위 문제로 실패 |
| H2 | 리라이트, 리다이렉트, 가중치, 미러링은 Ingress에서 표준으로 불가능하다 | I3–I5, I8, I9 | **지지**: 헤더, 가중치, 미러링은 N/A. 리라이트와 리다이렉트는 Traefik 전용 Middleware 필요 |
| H3 | HTTPRoute는 같은 의도를 더 짧은 설정으로 표현한다 | 설정 줄 수 비교 | **지지** (리라이트 13 vs 22, 리다이렉트 15 vs 23). 기본 라우팅은 Ingress가 3줄 더 김 |
| H4 | 교차 namespace 참조와 호스트 선점은 HTTPRoute에서만 통제된다 | I6, I7, G8, G9 | **지지** |
| H5 | 새 라우트의 반영 속도는 두 API가 같다 | P1, P2 (각 10회 × 3실행) | **기각 (생성 시)**: 새 라우트는 Ingress 1.8 s, HTTPRoute 0.3 s. 경로 변경은 같음 |

### 4.2 테스트 목록

| ID | API | 기능 | 표준 여부 |
|---|---|---|---|
| I1 / G1 | 둘 다 | 호스트 기반 라우팅 | 표준 |
| I2a / G2a | 둘 다 | 경로 Exact 매칭 | 표준 |
| I2b / G2b | 둘 다 | 경로 Prefix 매칭 | 표준 |
| I2c / G2c | 둘 다 | Exact가 `/exact/more`에 매칭되지 않음 | 표준 |
| I2d | Ingress | Exact + Traefik `router.priority` annotation | Traefik 전용 |
| I3 / G3 | Ingress: N/A, HTTPRoute | 헤더 매칭 `x-canary: 1` | Ingress에 없음 |
| I8 / G4 | Ingress: N/A, HTTPRoute | 가중치 분산 80/20 (500회, ±5%p) | Ingress에 없음 |
| I9 / G5 | Ingress: N/A, HTTPRoute | 요청 미러링 (shadow 로그 확인) | Ingress에 없음 |
| I4 / G6 | 둘 다 | `/old/foo` → `/foo` 리라이트 | Ingress: Traefik Middleware, HTTPRoute: 표준 |
| I5 / G7 | 둘 다 | 301 리다이렉트 | Ingress: Traefik Middleware, HTTPRoute: 표준 |
| I6 / G8 | 둘 다 | 다른 namespace의 백엔드 참조 | Ingress: 불가가 정상, HTTPRoute: ReferenceGrant |
| I7 / G9 | 둘 다 | 다른 namespace에서 호스트 선점 | Ingress: 관찰, HTTPRoute: `allowedRoutes: Same`이면 거부가 정상 |
| P1 | 둘 다 | 기존 경로 패치 → 새 경로 200 | 10회 × 3실행 |
| P2 | 둘 다 | 새 라우트 생성 → 새 호스트 첫 200 | 10회 × 3실행 |

### 4.3 통제 변수

- 데이터 플레인: Traefik chart 43.3.1 (app v3.8.2) 1개, Ingress provider와 Gateway API provider를 **동시에** 켬
- 백엔드: `ealen/echo-server:0.9.2` (응답에 `HOSTNAME`, `originalUrl`이 들어 있어 어느 백엔드가 무엇을 받았는지 검증 가능)
- 클라이언트: 클러스터 내부 curl 파드, 모든 요청은 Traefik Service(80 포트) 경유
- Gateway API CRD: v1.6.1 고정. Ingress: `networking.k8s.io/v1`

## 5. 결과

자동 생성 요약은 [`results/SUMMARY.md`](results/SUMMARY.md)에 있습니다. 주요 값은 다음과 같습니다.

### 5.1 기능 비교

| 기능 | Ingress | Ingress 표준 여부 | HTTPRoute | HTTPRoute 표준 여부 |
|---|---|---|---|---|
| 호스트 기반 라우팅 | PASS | yes | PASS | yes |
| 경로 Exact 매칭 (/exact) | **FAIL** | yes | PASS | yes |
| 경로 Prefix 매칭 (/api) | PASS | yes | PASS | yes |
| Exact가 하위 경로에 매칭되지 않음 | PASS | yes | PASS | yes |
| Exact + Traefik 우선순위 annotation | PASS | vendor | — | — |
| 헤더 매칭 | N/A | no | PASS | yes |
| 가중치 분산 80/20 | N/A | no | PASS | yes |
| 요청 미러링 | N/A | no | PASS | yes |
| 경로 리라이트 | PASS | vendor | PASS | yes |
| 301 리다이렉트 | PASS | vendor | PASS | yes |
| 다른 namespace 백엔드 참조 | PASS (정상 거부) | no | PASS | yes |
| 다른 namespace에서 호스트 선점 | OBS (허용됨) | no | PASS (정상 거부) | yes |

PASS는 기대한 동작이 나왔다는 뜻입니다. Ingress의 "다른 namespace 백엔드 참조 PASS"는 Ingress가 참조를 **거부한 것**이 기대 동작이라는 뜻입니다. "OBS"는 기대치를 정하지 않고 관찰만 했다는 뜻입니다.

### 5.2 설정 반영 지연 (3회 실행 × 10 trial, ms)

| 시나리오 | API | 중앙값 | 최소 | 최대 |
|---|---|---|---|---|
| 기존 경로 변경 | Ingress | 254 | 128 | 2,103 |
| 기존 경로 변경 | HTTPRoute | 248 | 133 | 1,958 |
| 새 라우트 생성 → 첫 200 | **Ingress** | **1,767** | 134 | 2,066 |
| 새 라우트 생성 → 첫 200 | **HTTPRoute** | **288** | 144 | 631 |

실행별 중앙값도 같은 방향이었습니다. 새 라우트 생성에서 Ingress는 1,712–1,835 ms, HTTPRoute는 266–395 ms였습니다. 기존 경로 변경의 최대값 약 1.9–2.1 s는 두 API에서 모두 나타났고, 원인은 확인하지 못했습니다. 측정 방법은 호스트가 `kubectl` 호출 직전 시각을 기록하고, 클러스터 안의 폴러가 200을 받은 시각을 기록하는 방식입니다. 두 시계는 같은 커널 시계를 씁니다. 값에는 `kubectl` 프로세스 시간(약 50–100 ms)이 포함되며 두 API에 동일하게 적용됩니다.

### 5.3 같은 의도의 설정 크기 (YAML 줄 수)

| 의도 | Ingress (오브젝트 포함) | HTTPRoute | Ingress에서 추가로 필요한 것 |
|---|---|---|---|
| 기본 호스트 라우팅 | 12 | 9 | 없음 |
| Exact + Prefix 경로 | 13 | 13 | 없음 (단, Exact 우선순위는 I2d처럼 annotation 필요) |
| 경로 리라이트 | 22 | 13 | Middleware + annotation |
| 301 리다이렉트 | 23 | 15 | Middleware + annotation |

## 6. 분석

### Ingress의 장점
- 단순합니다. 기본 호스트 라우팅은 오브젝트 하나로 끝납니다. 이 실험에서 줄 수는 Ingress 12줄, HTTPRoute 9줄로 HTTPRoute가 더 짧았습니다. 다만 HTTPRoute는 Gateway를 미리 만들어 두어야 합니다.
- 거의 모든 컨트롤러가 지원하는 가장 넓은 생태계입니다. 기존 Ingress 자산이 많다면 이식 비용이 낮습니다(이 실험에서는 확인하지 않음).

### Ingress의 단점 (실험으로 확인)
- 고급 기능이 표준에 없어서 annotation이나 컨트롤러 전용 CRD에 의존합니다. 이 실험에서 헤더, 가중치, 미러링은 Ingress로 표현할 수 없었습니다.
- 같은 리라이트 기능이 Traefik에서는 Middleware + annotation, 다른 컨트롤러에서는 다른 annotation이 필요할 것입니다. 이식성이 떨어집니다.
- 경로 매칭 우선순위가 컨트롤러 기본값에 따라 달라졌습니다. Traefik은 규칙 길이로 우선순위를 정해서 `Exact /exact`가 `Prefix /`에 밀렸습니다.
- 교차 namespace 참조가 불가능합니다. 백엔드를 공유하려면 Service를 복제하거나 다른 방법을 써야 합니다.
- 누구나 호스트를 선점할 수 있습니다(I7 허용).
- 오류가 상태로 드러나지 않습니다. 없는 Service를 참조해도 Ingress의 `status`는 비어 있었고, 원인은 컨트롤러 로그의 `Cannot create service`에서만 보였습니다.
- 새 Ingress가 반영되는 데 약 1.8 s가 걸렸습니다(이 실험 환경 기준). 원인은 확인하지 못했습니다.

### Gateway API + HTTPRoute의 장점 (실험으로 확인)
- 표준 기능 범위가 넓습니다. 헤더, 쿼리, 메서드, 가중치, 미러링, 리라이트, 리다이렉트가 모두 표준 필드입니다.
- 역할 분리와 권한 모델이 있습니다. `allowedRoutes`로 namespace를 제한하고, `ReferenceGrant`로 교차 namespace 참조를 명시적으로 허용합니다.
- 상태 보고가 풍부합니다. `Accepted`, `ResolvedRefs` 조건으로 어떤 라우트가 왜 거부됐는지 `kubectl describe`에서 바로 알 수 있습니다.
- 새 라우트 반영이 빠릅니다(이 환경에서 288 ms).
- 같은 의도의 설정이 더 짧았습니다(리라이트 13 vs 22, 리다이렉트 15 vs 23).

### Gateway API의 단점
- 리소스가 여러 개입니다(GatewayClass, Gateway, HTTPRoute, ReferenceGrant). 단일 앱을 노출하는 간단한 경우에는 Gateway를 먼저 만들어야 해서 Ingress보다 준비 단계가 많습니다. 이 실험에서는 Gateway를 미리 만들어 두고 HTTPRoute만 비교했습니다.
- CRD를 설치하고 버전을 맞춰야 합니다. Gateway API 버전과 구현체 버전의 호환성을 확인해야 합니다(이 실험에서 Envoy Gateway 번들 CRD가 v1.6.1이었던 사례가 있음).
- 구현체마다 지원 기능 범위가 다릅니다. 이 실험은 Traefik 하나만 사용했으므로 다른 구현체의 지원 여부는 확인하지 않았습니다.

### 언제 무엇을 쓰는지 (실험 기준 판단)
- **단순 노출 + 기존 Ingress 자산이 많음**: Ingress가 현실적입니다. 다만 고급 기능은 컨트롤러 종속 annotation을 감수해야 합니다.
- **여러 팀이 한 클러스터를 공유, 헤더 기반 라우팅, 카나리 배포, 미러링, 교차 namespace 백엔드가 필요**: Gateway API + HTTPRoute가 맞습니다. 이 실험에서 Ingress로는 같은 기능을 표준으로 쓸 수 없었습니다.
- **새 프로젝트**: Gateway API를 기본으로 두는 것이 합리적입니다. 이 실험의 결과도 그 방향을 가리킵니다.

## 7. 실험 중 발견한 함정

1. **Traefik Ingress에서 Exact 경로가 Prefix `/`에 밀림.** 같은 Ingress 안에 둘을 두면 Traefik의 기본 우선순위(규칙 길이)가 `PathPrefix(/)`를 선택합니다. Ingress를 분리하고 `traefik.ingress.kubernetes.io/router.priority` annotation을 주면 해결됩니다(I2d로 확인).
2. **Traefik Ingress의 annotation 접두사는 `traefik.ingress.kubernetes.io/`입니다.** 처음에 `traefik.io/`로 적용했을 때는 미들웨어가 적용되지 않아 리라이트가 FAIL했습니다. 이 함정은 annotation 이름이 컨트롤러마다 다르다는 점을 보여 줍니다.
3. **Traefik Gateway 리스너 포트는 entryPoint 포트(8000)와 일치해야 합니다.** Service는 80을 그대로 노출합니다.
4. **Traefik chart를 `helm --wait`로 설치하면 시간 초과가 납니다.** Helm이 LoadBalancer IP를 기다리는데 kind에는 IP가 없습니다. Deployment `rollout status`로 대체했습니다.
5. **RequestRedirect 필터가 있는 규칙에는 backendRefs를 둘 수 없습니다.** 스펙 검증에서 거부됩니다.
6. **Ingress에 없는 Service를 참조하면 Ingress 상태에는 아무것도 나타나지 않습니다.** 확인은 컨트롤러 로그로만 가능했습니다.

## 8. 한계

- **Traefik 하나만 사용했습니다.** Traefik은 Ingress와 Gateway API를 같은 데이터 플레인에서 처리하므로 API 비교에는 좋지만, 다른 컨트롤러(ingress-nginx, Istio, Envoy Gateway 등)에서 같은 결과가 나올지는 모릅니다. 특히 Ingress 쪽은 컨트롤러마다 annotation이 달라서 결과가 크게 달라질 수 있습니다.
- **처리량과 리소스는 측정하지 않았습니다.** 두 API가 같은 프록시를 쓰므로 데이터 플레인 성능 차이는 예상하기 어렵습니다. 대신 제어 경로(설정 반영)를 측정했습니다. 이전 실험에서 backend echo 서버가 병목이었던 문제를 피하려고 부하 테스트를 뺐습니다.
- **kind, WSL2 단일 환경입니다.** LoadBalancer IP, 다중 노드 네트워크, 많은 라우트 규모에서는 결과가 달라질 수 있습니다.
- **Gateway API 표준 conformance 테스트는 실행하지 않았습니다.** 기능 검증은 자체 시나리오입니다.
- **Ingress 반영 지연의 원인은 확인하지 못했습니다.** 새 Ingress가 1.8 s 걸리는 이유(예: 컨트롤러 리싱크, 상태 업데이트 경로)는 가설만 있습니다.
- **TLS, 타임아웃, 재시도, 인증 정책은 다루지 않았습니다.** Ingress의 TLS는 표준이지만 이 실험에서는 측정하지 않았습니다.

## 9. 재현 방법

필요 도구: `docker`, `kind`, `kubectl`, `helm` (v3), `python3`, 인터넷 (github.com, docker.io, ghcr.io, traefik.github.io)

```bash
scripts/run-all.sh
# 결과: results/functional.csv, results/propagation-run{1,2,3}.csv, results/SUMMARY.md
```

개별 실행:
- `scripts/install-traefik.sh`: Traefik 설치 (Ingress + Gateway API 둘 다 활성화)
- `kubectl apply -f manifests/ingress/ -f manifests/gateway/`: 테스트 리소스
- `tests/functional.sh`: 기능 비교
- `scripts/bench.sh`: 반영 지연 (P1, P2)
- `python3 scripts/summarize.py`: 요약 생성

### 저장소 구조

```
kind-config.yaml                   kind 클러스터 (노드 3개, 이름 ingvsgw)
manifests/backends/                echo 백엔드 (lab: app-v1, app-v2, api, shadow / team-b / other)
manifests/ingress/                 Ingress (I1–I7), Traefik Middleware, 우선순위 annotation 예시, 반영 실험용 Ingress
manifests/gateway/                 Gateway 2개, HTTPRoute (G1–G9), ReferenceGrant
scripts/install-traefik.sh         Traefik 설치
scripts/bench.sh                   P1, P2 반영 지연 측정
scripts/poller.py                  반영 지연 측정용 폴러 (파드 내부 실행)
scripts/common.sh                  공통 함수
scripts/run-all.sh                 전체 실행
scripts/summarize.py               results/SUMMARY.md 생성
tests/functional.sh                I*/G* 기능 비교
results/                           원시 CSV, 로그, SUMMARY.md
```

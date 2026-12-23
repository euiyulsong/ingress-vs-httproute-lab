"""Builds results/SUMMARY.md from results/functional.csv, results/propagation-run*.csv and the manifests."""
import csv, glob, os, re, statistics
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
def p(*a): return os.path.join(ROOT, *a)
L = ["# 자동 생성 요약 (scripts/summarize.py)", ""]

# ---- 1. functional
rows = list(csv.DictReader(open(p("results/functional.csv"))))
by = {r["id"]: r for r in rows}
pairs = [
    ("호스트 기반 라우팅", "I1", "G1"),
    ("경로 Exact 매칭 (/exact)", "I2a", "G2a"),
    ("경로 Prefix 매칭 (/api)", "I2b", "G2b"),
    ("Exact가 하위 경로에 매칭되지 않음", "I2c", "G2c"),
    ("Exact + Traefik 우선순위 annotation", "I2d", None),
    ("헤더 매칭", "I3", "G3"),
    ("가중치 트래픽 분산 80/20", "I8", "G4"),
    ("요청 미러링", "I9", "G5"),
    ("경로 리라이트 /old → /", "I4", "G6"),
    ("301 리다이렉트", "I5", "G7"),
    ("다른 namespace의 backend 참조", "I6", "G8"),
    ("다른 namespace에서 호스트 선점", "I7", "G9"),
]
L += ["## 1. 기능 비교 (같은 Traefik 데이터 플레인)", "",
      "| 기능 | Ingress 결과 | Ingress 표준 여부 | HTTPRoute 결과 | HTTPRoute 표준 여부 |", "|---|---|---|---|---|"]
for name, i, g in pairs:
    ir = by.get(i, {}); gr = by.get(g, {}) if g else {}
    L.append(f"| {name} | {ir.get('result','-')} | {ir.get('standard','-')} | {gr.get('result','-') if g else '-'} | {gr.get('standard','-') if g else '-'} |")
L += ["", "세부 값 (detail):", ""]
for r in rows:
    L.append(f"- `{r['id']}` {r['feature']} → **{r['result']}** — {r['detail']}")
L.append("")

# ---- 2. propagation
runs = sorted(glob.glob(p("results/propagation-run*.csv")))
data = {}
for f in runs:
    for r in csv.DictReader(open(f)):
        data.setdefault((r["test"], r["api"]), []).append(int(r["ms"]))
L += [f"## 2. 설정 반영 지연 ({len(runs)}회 실행 × 10 trial, 단위 ms)", "",
      "| 시나리오 | API | 중앙값 | 최소 | 최대 | 샘플 수 |", "|---|---|---|---|---|---|"]
names = {"P1": "기존 경로 변경 (패치)", "P2": "새 라우트 생성 → 첫 200"}
for t in ["P1", "P2"]:
    for a in ["Ingress", "HTTPRoute"]:
        v = data.get((t, a), [])
        if v:
            L.append(f"| {names[t]} | {a} | {statistics.median(v):.0f} | {min(v)} | {max(v)} | {len(v)} |")
L.append("")

# ---- 3. config size
def docs(path):
    text = open(p(path)).read()
    return [d for d in re.split(r"\n---\n", text) if d.strip()]
def obj(name, files):
    for f in files:
        for d in docs(f):
            if re.search(rf"^\s*name: {re.escape(name)}\b", d, re.M) or re.search(rf"name: {re.escape(name)}[,}}]", d):
                return d
    return ""
ing_files = ["manifests/ingress/ingress.yaml", "manifests/ingress/middlewares.yaml"]
gw_files = ["manifests/gateway/httproutes.yaml"]
L += ["## 3. 같은 의도를 표현하는 설정 크기", "",
      "| 의도 | Ingress 줄 수 (오브젝트 포함) | HTTPRoute 줄 수 | Ingress에서 필요한 Traefik 전용 리소스/annotation |", "|---|---|---|---|"]
cases = [("기본 호스트 라우팅", ["i1-basic"], ["g1-basic"], "없음"),
         ("Exact + Prefix 경로", ["i2-paths"], ["g2-paths"], "없음 (단, Exact 우선순위 문제 → I2d는 annotation 필요)"),
         ("경로 리라이트", ["i4-rewrite"] , ["g6-rewrite"], "Middleware(stripPrefix) + annotation"),
         ("301 리다이렉트", ["i5-redirect"], ["g7-redirect"], "Middleware(redirectRegex) + annotation")]
for label, ings, gws, vendor in cases:
    ilines = sum(len(obj(n, ing_files).splitlines()) for n in ings)
    if label == "경로 리라이트": ilines += len(obj("strip-old", ing_files).splitlines())
    if label == "301 리다이렉트": ilines += len(obj("moved-to-basic", ing_files).splitlines())
    glines = sum(len(obj(n, gw_files).splitlines()) for n in gws)
    L.append(f"| {label} | {ilines} | {glines} | {vendor} |")
L.append("")
open(p("results/SUMMARY.md"), "w").write("\n".join(L) + "\n")
print("wrote", p("results/SUMMARY.md"))

"""
품질 규칙 6개 계산 (정의서 4-2와 같은 정의)

- 정의는 python/태블로_요약표.py의 '품질_신호등' 계산과 같다.
  같은 데이터면 tableau/품질_신호등.csv와 같은 값이 나와야 한다.
- DB에는 읽기만 한다(연결할 때 읽기 전용 트랜잭션으로 연다).
"""
import os
from pathlib import Path

import psycopg

# 달 이름: DB의 source_file 값 <-> 화면에 쓰는 'YYYY-MM'
FILES = ["2019-Oct", "2019-Nov", "2019-Dec", "2020-Jan", "2020-Feb"]
MONTH = {"2019-Oct": "2019-10", "2019-Nov": "2019-11", "2019-Dec": "2019-12",
         "2020-Jan": "2020-01", "2020-Feb": "2020-02"}
FILE_OF = {v: k for k, v in MONTH.items()}
KO = {"view": "조회", "cart": "담기", "remove_from_cart": "빼기", "purchase": "구매"}

RULES = [
    {"번호": 1, "규칙": "적재 행 수 = 원본 줄 수 − 1", "경고 기준": "1행이라도 다르면"},
    {"번호": 2, "규칙": "가격 0 이하 비율", "경고 기준": "0.5% 초과"},
    {"번호": 3, "규칙": "접속 빈 값 비율", "경고 기준": "0.1% 초과"},
    {"번호": 4, "규칙": "브랜드 빈 값 비율", "경고 기준": "35% 미만 또는 50% 초과"},
    {"번호": 5, "규칙": "카테고리 이름 빈 값 비율", "경고 기준": "97% 미만 또는 99.5% 초과"},
    {"번호": 6, "규칙": "완전 중복 비율(빼기 / 담기 / 조회·구매)",
     "경고 기준": "빼기 20% 미만·30% 초과 / 담기 5% 초과 / 조회·구매 0.5% 초과"},
]

# 달 하나를 행동별로 센다.
# 완전 중복 = 같은 파일 안에서 시각·행동·상품·손님·접속·가격 여섯 칸이 모두 같은 행
MONTH_SQL = """
WITH base AS (
    SELECT event_time, event_type, product_id, user_id, user_session, price,
           brand, category_code
    FROM cosmetics.events_raw
    WHERE source_file = %(f)s
),
a AS (
    SELECT event_type,
           COUNT(*)                                       AS n,
           COUNT(*) FILTER (WHERE price = 0)              AS zero,
           COUNT(*) FILTER (WHERE price < 0)              AS neg,
           COUNT(*) FILTER (WHERE user_session IS NULL)   AS sess_null,
           COUNT(*) FILTER (WHERE brand IS NULL)          AS brand_null,
           COUNT(*) FILTER (WHERE category_code IS NULL)  AS code_null
    FROM base
    GROUP BY event_type
),
d AS (
    SELECT event_type, COUNT(*) AS dedup
    FROM (SELECT event_type FROM base
          GROUP BY event_time, event_type, product_id, user_id, user_session, price) g
    GROUP BY event_type
)
SELECT a.event_type, a.n, a.zero, a.neg, a.sess_null, a.brand_null, a.code_null, d.dedup
FROM a JOIN d USING (event_type)
ORDER BY a.event_type
"""


def normalize_month(month: str) -> str:
    """'2020-02', '2020-Feb', '2020년 2월' 같은 입력을 DB의 source_file 값으로 바꾼다."""
    m = month.strip().replace("년", "-").replace("월", "").replace(" ", "")
    if m in FILES:
        return m
    parts = m.split("-")
    if len(parts) == 2 and parts[1].isdigit():
        m = f"{parts[0]}-{int(parts[1]):02d}"
    if m in FILE_OF:
        return FILE_OF[m]
    raise ValueError(f"'{month}'는 없는 달이야. 쓸 수 있는 달: {', '.join(MONTH.values())}")


def connect():
    """읽기 전용 연결. 접속 정보는 PGHOST, PGPORT, PGDATABASE, PGUSER, PGPASSWORD 환경 변수에서 읽는다."""
    timeout_ms = int(os.environ.get("QUALITY_TIMEOUT_MS", "600000"))
    return psycopg.connect(
        options=f"-c default_transaction_read_only=on -c statement_timeout={timeout_ms}",
        autocommit=False,
    )


def count_by_event(conn, f: str) -> list[dict]:
    with conn.cursor() as cur:
        cur.execute("SET LOCAL work_mem = '256MB'")
        cur.execute(MONTH_SQL, {"f": f})
        cols = [c.name for c in cur.description]
        rows = [dict(zip(cols, r)) for r in cur.fetchall()]
    conn.rollback()  # 읽기만 했으니 그냥 닫는다
    if not rows:
        raise ValueError(f"DB에 {MONTH[f]} 데이터가 없어(source_file = '{f}').")
    return rows


_raw_cache: dict[str, int] = {}


def raw_rows(f: str) -> int | None:
    """원본 CSV의 데이터 행 수(줄 수 − 제목 줄 1). 마지막 줄에 줄바꿈이 없으면 그 줄도 센다.
    RAW_CSV_DIR이 없거나 파일이 없으면 None."""
    raw_dir = os.environ.get("RAW_CSV_DIR")
    if not raw_dir:
        return None
    path = Path(raw_dir) / f"{f}.csv"
    if not path.exists():
        return None
    key = f"{path}:{path.stat().st_mtime_ns}"
    if key not in _raw_cache:
        n, last = 0, b"\n"
        with open(path, "rb") as fh:
            for chunk in iter(lambda: fh.read(1 << 24), b""):
                n += chunk.count(b"\n")
                last = chunk[-1:]
        _raw_cache[key] = n + (0 if last == b"\n" else 1) - 1
    return _raw_cache[key]


def pct(a, b):
    return 100 * a / b if b else 0.0


def judge_month(rows: list[dict], raw: int | None) -> list[dict]:
    """행동별 숫자로 규칙 6개를 판정한다."""
    by = {r["event_type"]: r for r in rows}
    n = sum(r["n"] for r in rows)
    price = pct(sum(r["zero"] + r["neg"] for r in rows), n)
    sess = pct(sum(r["sess_null"] for r in rows), n)
    brand = pct(sum(r["brand_null"] for r in rows), n)
    code = pct(sum(r["code_null"] for r in rows), n)

    def dup(et):
        r = by.get(et)
        return pct(r["n"] - r["dedup"], r["n"]) if r else 0.0

    drem, dcart = dup("remove_from_cart"), dup("cart")
    dvp = max(dup("view"), dup("purchase"))

    if raw is None:
        r1 = (f"적재 {n:,}행 / 원본 확인 못 함(RAW_CSV_DIR 또는 파일 없음)", None)
    else:
        r1 = (f"적재 {n:,}행 / 원본 {raw:,}행", raw == n)
    vals = {
        1: r1,
        2: (f"{price:.2f}%", price <= 0.5),
        3: (f"{sess:.2f}%", sess <= 0.1),
        4: (f"{brand:.1f}%", 35 <= brand <= 50),
        5: (f"{code:.1f}%", 97 <= code <= 99.5),
        6: (f"{drem:.1f} / {dcart:.1f} / {dvp:.1f}%", 20 <= drem <= 30 and dcart <= 5 and dvp <= 0.5),
    }
    out = []
    for rule in RULES:
        v, ok = vals[rule["번호"]]
        out.append({**rule, "값": v, "판정": "확인 못 함" if ok is None else ("통과" if ok else "경고")})
    return out


def breakdown(rows: list[dict]) -> list[dict]:
    """행동별(조회·담기·빼기·구매)로 나눠 본 값. 경고가 어디서 나왔는지 좁힐 때 쓴다."""
    order = ["view", "cart", "remove_from_cart", "purchase"]
    out = []
    for r in sorted(rows, key=lambda r: order.index(r["event_type"]) if r["event_type"] in order else 9):
        n = r["n"]
        out.append({
            "행동": KO.get(r["event_type"], r["event_type"]),
            "행 수": n,
            "가격 0 행": r["zero"],
            "가격 음수 행": r["neg"],
            "가격 0 이하 비율(%)": round(pct(r["zero"] + r["neg"], n), 2),
            "접속 빈 값 비율(%)": round(pct(r["sess_null"], n), 3),
            "브랜드 빈 값 비율(%)": round(pct(r["brand_null"], n), 1),
            "카테고리 이름 빈 값 비율(%)": round(pct(r["code_null"], n), 1),
            "군더더기 중복 행": n - r["dedup"],
            "완전 중복 비율(%)": round(pct(n - r["dedup"], n), 1),
        })
    return out

# =====================================================================
# 검증 V4 확장: 검증 단계(V1·V2·V3·V7)의 숫자를 원본 CSV에서 다시 계산해 SQL과 대조하고,
#               "기준선보다 몇 %p" 같은 차이를 반올림 전 값과 손님 단위 95% 범위로 구한다
# 왜: (1) V4(V4_파이썬_대조.py, V4_추가_대조.py)는 결론의 핵심 숫자를 다시 계산했다.
#         검증 단계의 표(sql/24 ~ 27)도 SQL과 같은지 본다.
#     (2) 보고서에 적는 차이(%p)와 절반 기준선은 반올림한 표 값끼리 빼지 않고 반올림 전 값으로 구하고,
#         sql/30(V7)과 같은 방법으로 손님 단위 범위를 붙인다.
#     표는 sql/24 ~ 27 결과 주석과 같은 순서로 찍는다(값은 반올림 전, 소수 넷째 자리).
# 실행: 프로젝트 폴더에서 python python/V4_검증값_대조.py  (duckdb 필요, 원본 CSV는 data/raw)
#       (인자 1 = 원본 CSV 폴더, 인자 2 = 임시 폴더)
# 거리 d = (T시간 값) − (1시간 값) ÷ 2 (%p). 음수면 절반 기준을 지킴, 양수면 못 지킴. ± = 95% 범위
# 결과: 맨 아래 "결과 기록"에 적는다
# =====================================================================
import sys, time, math
import duckdb

RAW = sys.argv[1] if len(sys.argv) > 1 else 'data/raw'
TMP = sys.argv[2] if len(sys.argv) > 2 else '.duckdb_tmp'
t0 = time.time()
con = duckdb.connect()
con.execute("SET threads = 2")
con.execute("SET preserve_insertion_order = true")
con.execute(f"SET temp_directory = '{TMP}'")

FILES = ["2019-Oct", "2019-Nov", "2019-Dec", "2020-Jan", "2020-Feb"]
COLS = ("{'event_time':'VARCHAR','event_type':'VARCHAR','product_id':'BIGINT','category_id':'BIGINT',"
        "'category_code':'VARCHAR','brand':'VARCHAR','price':'DOUBLE','user_id':'BIGINT','user_session':'VARCHAR'}")
con.execute("CREATE TABLE ev AS " + " UNION ALL ".join(
    f"SELECT strptime(replace(event_time, ' UTC', ''), '%Y-%m-%d %H:%M:%S') AS event_time, "
    f"event_type, product_id, category_id, user_id, user_session, price "
    f"FROM read_csv('{RAW}/{f}.csv', header = true, columns = {COLS})" for f in FILES))

con.execute("CREATE TABLE buys AS SELECT user_id, product_id, category_id, event_time FROM ev WHERE event_type = 'purchase'")
con.execute("CREATE TABLE rems AS SELECT user_id, product_id, event_time FROM ev WHERE event_type = 'remove_from_cart'")
con.execute("CREATE TABLE carts AS SELECT user_id, event_time, user_session, rowid AS rid FROM ev WHERE event_type = 'cart'")
con.execute("CREATE TABLE sess AS SELECT user_id, user_session, MIN(event_time) AS s0 FROM ev "
            "WHERE user_session IS NOT NULL GROUP BY 1, 2")
# 처음 담기(손님 × 상품). cat_min = 가장 작은 카테고리 번호(cart_times, D1), cat_first = 처음 담은 줄의 카테고리(pair_times, D3)
con.execute("""
CREATE TABLE pairs AS
SELECT user_id, product_id, MIN(event_time) AS cart_time, MIN(category_id) AS cat_min,
       arg_min_null(category_id, (event_time, rowid)) AS cat_first,
       arg_min_null(price, (event_time, rowid)) AS price_first   -- 처음 담은 줄의 가격(sql/08 cart_first, H10)
FROM ev WHERE event_type = 'cart' GROUP BY 1, 2
""")
con.execute("DROP TABLE ev")
# 큰손: 5개월 동안 담은 쌍 수 기준 위에서부터의 누적 비율(sql/25와 같은 CUME_DIST)
con.execute("CREATE TABLE heavy AS SELECT user_id, cume_dist() OVER (ORDER BY COUNT(*) DESC) AS top_share "
            "FROM pairs GROUP BY user_id")
print(f"재료 준비 ({time.time() - t0:.0f}초)", flush=True)

def first_times(name, cat, days):
    """담은 뒤 days일 안에 같은 상품을 처음 산 때(fs), 같은 카테고리 다른 상품을 처음 산 때(fsim), 처음 뺀 때(fr)"""
    con.execute(f"""
    CREATE TABLE {name} AS
    WITH s AS (SELECT p.user_id, p.product_id, MIN(x.event_time) t FROM pairs p JOIN buys x
                 ON x.user_id = p.user_id AND x.product_id = p.product_id
                AND x.event_time >= p.cart_time AND x.event_time < p.cart_time + INTERVAL {days} DAY GROUP BY 1, 2),
         c AS (SELECT p.user_id, p.product_id, MIN(x.event_time) t FROM pairs p JOIN buys x
                 ON x.user_id = p.user_id AND x.category_id = p.{cat} AND x.product_id <> p.product_id
                AND x.event_time >= p.cart_time AND x.event_time < p.cart_time + INTERVAL {days} DAY GROUP BY 1, 2),
         r AS (SELECT p.user_id, p.product_id, MIN(x.event_time) t FROM pairs p JOIN rems x
                 ON x.user_id = p.user_id AND x.product_id = p.product_id
                AND x.event_time >= p.cart_time AND x.event_time < p.cart_time + INTERVAL {days} DAY GROUP BY 1, 2)
    SELECT p.user_id, p.product_id, p.cart_time, p.price_first, s.t AS fs, c.t AS fsim, r.t AS fr
    FROM pairs p LEFT JOIN s USING (user_id, product_id) LEFT JOIN c USING (user_id, product_id)
                 LEFT JOIN r USING (user_id, product_id)
    """)

first_times("ct", "cat_min", 10)     # cart_times (D1·V1·V2-1·V3-4)
first_times("pt", "cat_first", 30)   # pair_times (D3·V3-1)

# ---------------------------------------------------------------------
# 쌍 단위: (손님, 담은 달, 10월 첫 주 여부, T)마다 대기 쌍 수와 낭비 쌍 수(7일·14일)
# ---------------------------------------------------------------------
TP = [1, 3, 4, 6, 10, 12, 24, 48, 72]
def pair_long(name, src, cutoff):
    con.execute(f"""
    CREATE TABLE {name} AS
    WITH x AS (
        SELECT p.user_id, strftime(p.cart_time, '%m') AS m, p.cart_time < TIMESTAMP '2019-10-08' AS wk1, t.h,
               p.cart_time + to_hours(t.h) AS send_time,
               least(p.fs, p.fsim) AS bought, least(p.fs, p.fsim, p.fr) AS resolved
        FROM {src} p CROSS JOIN (SELECT unnest({TP}) AS h) t
        WHERE p.cart_time < TIMESTAMP '{cutoff}')
    SELECT x.user_id, x.m, x.wk1, x.h, hv.top_share,
           COUNT(*) AS pend,
           COUNT(*) FILTER (WHERE bought < send_time + INTERVAL 7 DAY)  AS w7,
           COUNT(*) FILTER (WHERE bought < send_time + INTERVAL 14 DAY) AS w14
    FROM x JOIN heavy hv USING (user_id)
    WHERE resolved IS NULL OR resolved >= send_time
    GROUP BY 1, 2, 3, 4, 5
    """)

pair_long("pw", "ct", "2020-02-20")     # 7일(D1과 같은 대상)
pair_long("pw14", "pt", "2020-02-13")   # 14일(V3-1과 같은 대상)
# 손님 한 표: 손님마다 자기 대기 쌍 중 낭비 쌍 비율(한 사람 = 1)
for src, dst in (("pw", "vote"), ("pw14", "vote14")):
    con.execute(f"""CREATE TABLE {dst} AS
    SELECT user_id, h, top_share, 1 AS n, SUM(w7)::DOUBLE / SUM(pend) AS y7, SUM(w14)::DOUBLE / SUM(pend) AS y14
    FROM {src} GROUP BY 1, 2, 3""")
print(f"쌍 단위 준비 ({time.time() - t0:.0f}초)", flush=True)

# ---------------------------------------------------------------------
# 알림 단위: T시간 구간(같은 초는 원본 줄 순서로), 발송 = 마지막 담기 + T, 그 구간에 처음 담은 상품
# ---------------------------------------------------------------------
TA = [1, 4, 12, 24, 48]
con.execute("""CREATE TABLE al (h INT, user_id BIGINT, ep BIGINT, ep_start TIMESTAMP, ep_end TIMESTAMP,
               send_time TIMESTAMP, last_session VARCHAR, k BIGINT, b7 BIGINT, b14 BIGINT, ks BIGINT)""")
for h in TA:
    con.execute("DROP TABLE IF EXISTS eps")
    con.execute(f"""
    CREATE TABLE eps AS
    WITH c AS (SELECT user_id, event_time, user_session, rid,
                      event_time - lag(event_time) OVER (PARTITION BY user_id ORDER BY event_time, rid) AS gap
               FROM carts),
         e AS (SELECT *, SUM(CASE WHEN gap IS NULL OR gap >= INTERVAL {h} HOUR THEN 1 ELSE 0 END)
                           OVER (PARTITION BY user_id ORDER BY event_time, rid ROWS UNBOUNDED PRECEDING) AS ep
               FROM c)
    SELECT user_id, ep, MIN(event_time) AS ep_start, MAX(event_time) AS ep_end,
           MAX(event_time) + INTERVAL {h} HOUR AS send_time,
           arg_max_null(user_session, (event_time, rid)) AS last_session
    FROM e GROUP BY 1, 2
    """)
    # k = 남은 상품(발송 때까지 안 사고 안 뺌), b7·b14 = 그중 발송 뒤 7·14일 안에 알아서 산 상품,
    # ks = 단순 규칙의 남은 상품(그 상품을 아직 안 삼)
    con.execute(f"""
    INSERT INTO al
    SELECT {h}, e.user_id, e.ep, e.ep_start, e.ep_end, e.send_time, e.last_session,
           COUNT(*) FILTER (WHERE least(p.fs, p.fsim, p.fr) IS NULL OR least(p.fs, p.fsim, p.fr) >= e.send_time),
           COUNT(*) FILTER (WHERE (least(p.fs, p.fsim, p.fr) IS NULL OR least(p.fs, p.fsim, p.fr) >= e.send_time)
                              AND least(p.fs, p.fsim) < e.send_time + INTERVAL 7 DAY),
           COUNT(*) FILTER (WHERE (least(p.fs, p.fsim, p.fr) IS NULL OR least(p.fs, p.fsim, p.fr) >= e.send_time)
                              AND least(p.fs, p.fsim) < e.send_time + INTERVAL 14 DAY),
           COUNT(*) FILTER (WHERE p.fs IS NULL OR p.fs >= e.send_time)
    FROM eps e JOIN pt p ON p.user_id = e.user_id AND p.cart_time >= e.ep_start AND p.cart_time <= e.ep_end
    WHERE e.send_time < TIMESTAMP '2020-02-23'
    GROUP BY 1, 2, 3, 4, 5, 6, 7
    """)
con.execute("""
CREATE TABLE av AS
SELECT al.*, strftime(ep_start, '%m') AS m, ep_start < TIMESTAMP '2019-10-08' AS wk1, hv.top_share, 1 AS n,
       (b7 > 0)::INT AS s7, (b7 = k)::INT AS l7, b7::DOUBLE / k AS m7,
       (b14 > 0)::INT AS s14, (b14 = k)::INT AS l14, b14::DOUBLE / k AS m14
FROM al JOIN heavy hv USING (user_id) WHERE k > 0
""")
# 결론 ④ 신호: 48시간 알림, 11월 이후 시작. 돌아옴 = 마지막 담기 뒤 ~ 발송 전에 다른 접속을 새로 시작, 최근 구매 = 구간 시작 전 30일 안 구매
con.execute("""
CREATE TABLE sig AS
SELECT a.user_id, a.ep, a.m, a.top_share, a.s7,
       EXISTS (SELECT 1 FROM sess x WHERE x.user_id = a.user_id AND x.s0 > a.ep_end AND x.s0 < a.send_time
                 AND x.user_session <> a.last_session)
    OR EXISTS (SELECT 1 FROM buys x WHERE x.user_id = a.user_id
                 AND x.event_time >= a.ep_start - INTERVAL 30 DAY AND x.event_time < a.ep_start) AS sg
FROM av a WHERE a.h = 48 AND a.ep_start >= TIMESTAMP '2019-11-01'
""")
print(f"알림 단위 준비 ({time.time() - t0:.0f}초)", flush=True)

# ---------------------------------------------------------------------
# 계산 도구
# ---------------------------------------------------------------------
def one(sql):
    return con.execute(sql).fetchone()[0]

def rate(tbl, where, y, n):
    """SUM(y) / SUM(n) × 100, T별"""
    return dict(con.execute(f"SELECT h, 100.0 * SUM({y}) / SUM({n}) FROM {tbl} WHERE {where} GROUP BY h").fetchall())

def dist(tbl, where, y, n, ha=24, hb=1):
    """거리 d = (ha 값) − (hb 값) ÷ 2 와 손님 단위 95% 범위(sql/30과 같은 방법). 값 = SUM(y) / SUM(n)"""
    return con.execute(f"""
    WITH s AS (SELECT user_id, h, SUM({n})::DOUBLE n, SUM({y})::DOUBLE y FROM {tbl}
               WHERE ({where}) AND h IN ({ha}, {hb}) GROUP BY 1, 2),
    u AS (SELECT user_id,
                 coalesce(SUM(n) FILTER (WHERE h = {hb}), 0) n1, coalesce(SUM(y) FILTER (WHERE h = {hb}), 0) y1,
                 coalesce(SUM(n) FILTER (WHERE h = {ha}), 0) n2, coalesce(SUM(y) FILTER (WHERE h = {ha}), 0) y2
          FROM s GROUP BY 1),
    k AS (SELECT SUM(n1) N1, SUM(y1) Y1, SUM(n2) N2, SUM(y2) Y2, COUNT(*)::DOUBLE G FROM u),
    f AS (SELECT (u.y2 - k.Y2 / k.N2 * u.n2) / k.N2 - 0.5 * (u.y1 - k.Y1 / k.N1 * u.n1) / k.N1 AS fd FROM u, k)
    SELECT 100 * k.Y1 / k.N1, 100 * k.Y2 / k.N2, 100 * (k.Y2 / k.N2 - 0.5 * k.Y1 / k.N1),
           100 * 1.96 * sqrt(k.G / (k.G - 1) * (SELECT SUM(fd * fd) FROM f))
    FROM k""").fetchone()

def ratio_ci(where):
    """④ 신호 있음 ÷ 없음(엄격). 로그를 씌워 손님 단위 범위를 구하고 다시 푼다(두 그룹에 같은 손님이 있어도 됨)"""
    r = con.execute(f"""
    WITH g AS (SELECT user_id, sg, COUNT(*)::DOUBLE n, SUM(s7)::DOUBLE y FROM sig WHERE {where} GROUP BY 1, 2),
    u AS (SELECT user_id, coalesce(SUM(n) FILTER (WHERE sg), 0) n1, coalesce(SUM(y) FILTER (WHERE sg), 0) y1,
                 coalesce(SUM(n) FILTER (WHERE NOT sg), 0) n0, coalesce(SUM(y) FILTER (WHERE NOT sg), 0) y0
          FROM g GROUP BY 1),
    k AS (SELECT SUM(n1) N1, SUM(y1) Y1, SUM(n0) N0, SUM(y0) Y0, COUNT(*)::DOUBLE G FROM u),
    f AS (SELECT (u.y1 - k.Y1 / k.N1 * u.n1) / k.Y1 - (u.y0 - k.Y0 / k.N0 * u.n0) / k.Y0 AS fl FROM u, k)
    SELECT k.N1, k.Y1, k.N0, k.Y0, (k.Y1 / k.N1) / (k.Y0 / k.N0),
           sqrt(k.G / (k.G - 1) * (SELECT SUM(fl * fl) FROM f)) FROM k""").fetchone()
    N1, Y1, N0, Y0, rr, se = r
    return int(N1), int(Y1), int(N0), int(Y0), rr, rr * math.exp(-1.96 * se), rr * math.exp(1.96 * se)

def row(*xs):
    out = []
    for x in xs:
        if x is None: out.append("-")
        elif isinstance(x, str): out.append(x)
        elif isinstance(x, int): out.append(f"{x:,}")
        else: out.append(f"{x:.4f}")
    print("  ".join(out))

def dline(label, r):
    v1, v2, d, pm = r
    print(f"{label}: 1시간 {v1:.4f}  T {v2:.4f}  d {d:+.5f} ± {pm:.5f}  ({d - pm:+.5f} ~ {d + pm:+.5f})")

M = ["10", "11", "12", "01", "02"]
EARLY, LATE = "m IN ('10', '11', '12')", "m IN ('01', '02')"

# ---------------------------------------------------------------------
# A. sql/24 ~ 27 결과 주석과 같은 표
# ---------------------------------------------------------------------
print("\n## 24-1 쌍 낭비율: T 전체 앞 뒤 10월 11월 12월 1월 2월")
cols = [rate("pw", w, "w7", "pend") for w in ["TRUE", EARLY, LATE] + [f"m = '{x}'" for x in M]]
for h in TP: row(h, *[c[h] for c in cols])

print("\n## 24-2 알아서 산 알림(엄격·느슨): T 엄격전체 앞 뒤 느슨전체 앞 뒤 엄격10월 11월 12월 1월 2월")
cols = ([rate("av", w, "s7", "n") for w in ["TRUE", EARLY, LATE]] + [rate("av", w, "l7", "n") for w in ["TRUE", EARLY, LATE]]
        + [rate("av", f"m = '{x}'", "s7", "n") for x in M])
for h in TA: row(h, *[c[h] for c in cols])

print("\n## 24-3 중간값: T 전체 앞 뒤 10월 11월 12월 1월 2월")
cols = [rate("av", w, "m7", "n") for w in ["TRUE", EARLY, LATE] + [f"m = '{x}'" for x in M]]
for h in TA: row(h, *[c[h] for c in cols])

print("\n## 24-4 달별 48시간 알림: 달 단순 우리 신호있음 그중삼 신호없음 그중삼")
for x in M + ["전체"]:
    w = "TRUE" if x == "전체" else f"m = '{x}'"
    simple = one(f"SELECT COUNT(*) FROM (SELECT *, strftime(ep_start, '%m') m FROM al) WHERE h = 48 AND ks > 0 AND {w}")
    rule = one(f"SELECT COUNT(*) FROM av WHERE h = 48 AND {w}")
    if x == "10":
        row(x, simple, rule, None, None, None, None)
    else:
        s = con.execute(f"SELECT COUNT(*) FILTER (WHERE sg), SUM(s7) FILTER (WHERE sg), COUNT(*) FILTER (WHERE NOT sg), "
                        f"SUM(s7) FILTER (WHERE NOT sg) FROM sig WHERE {w}").fetchone()
        row(x, simple, rule, *[int(v) for v in s])

print("\n## 25-1 쌍 낭비율, 큰손 제외: T 전체 0.1%뺌 1%뺌 5%뺌 손님한표 상위1%의대기쌍비중")
cols = [rate("pw", w, "w7", "pend") for w in ["TRUE", "top_share > 0.001", "top_share > 0.01", "top_share > 0.05"]]
cols.append(rate("vote", "TRUE", "y7", "n"))
cols.append(dict(con.execute("SELECT h, 100.0 * SUM(pend) FILTER (WHERE top_share <= 0.01) / SUM(pend) FROM pw GROUP BY h").fetchall()))
for h in TP: row(h, *[c[h] for c in cols])

print("\n## 25-2 알림, 큰손 제외: T 엄격1% 느슨1% 중간1% 엄격5% 느슨5% 중간5% 상위1%의알림비중")
cols = [rate("av", f"top_share > {c}", y, "n") for c in ("0.01", "0.05") for y in ("s7", "l7", "m7")]
cols.append(dict(con.execute("SELECT h, 100.0 * COUNT(*) FILTER (WHERE top_share <= 0.01) / COUNT(*) FROM av GROUP BY h").fetchall()))
for h in TA: row(h, *[c[h] for c in cols])

print("\n## 25-3 48시간, 큰손 제외: 경우 단순 우리 감소% 신호있음 그중삼 신호없음 그중삼 배수")
for label, w in (("전체", "TRUE"), ("상위1%뺌", "top_share > 0.01"), ("상위5%뺌", "top_share > 0.05")):
    simple = one(f"SELECT COUNT(*) FROM al JOIN heavy USING (user_id) WHERE h = 48 AND ks > 0 AND {w}")
    rule = one(f"SELECT COUNT(*) FROM av WHERE h = 48 AND {w}")
    N1, Y1, N0, Y0, rr, lo, hi = ratio_ci(w)
    row(label, simple, rule, 100.0 * (1 - rule / simple), N1, Y1, N0, Y0, rr)

print("\n## 26-1 쌍 7일·14일(2-13 전 담기): T 전체7 전체14 1%뺌7 1%뺌14 한표7 한표14")
cols = [rate("pw14", w, y, "pend") for w in ("TRUE", "top_share > 0.01") for y in ("w7", "w14")]
cols += [rate("vote14", "TRUE", y, "n") for y in ("y7", "y14")]
for h in TP: row(h, *[c[h] for c in cols])

print("\n## 26-2 알림 7일·14일(발송 2-16 전): T 엄격7 엄격14 느슨7 느슨14 중간7 중간14")
W16 = "send_time < TIMESTAMP '2020-02-16'"
cols = [rate("av", W16, y, "n") for y in ("s7", "s14", "l7", "l14", "m7", "m14")]
for h in TA: row(h, *[c[h] for c in cols])

print("\n## 27-1 쌍, 10월 첫 주 빼기: T 전체 10-08이후 첫주비중")
a, b = rate("pw", "TRUE", "w7", "pend"), rate("pw", "NOT wk1", "w7", "pend")
c = dict(con.execute("SELECT h, 100.0 * SUM(pend) FILTER (WHERE wk1) / SUM(pend) FROM pw GROUP BY h").fetchall())
for h in (1, 24, 48, 72): row(h, a[h], b[h], c[h])

print("\n## 27-2 알림, 10-08 이후 시작: T 엄격 전체 이후 느슨 전체 이후 중간 전체 이후 첫주비중")
cols = [rate("av", w, y, "n") for y in ("s7", "l7", "m7") for w in ("TRUE", "NOT wk1")]
cols.append(dict(con.execute("SELECT h, 100.0 * COUNT(*) FILTER (WHERE wk1) / COUNT(*) FROM av GROUP BY h").fetchall()))
for h in (1, 12, 24, 48): row(h, *[c[h] for c in cols])

print("\n## 27-3 48시간 알림 감소: 범위 단순 우리 감소%")
for label, w in (("전체", "TRUE"), ("10-08이후", "ep_start >= TIMESTAMP '2019-10-08'"), ("첫주", "ep_start < TIMESTAMP '2019-10-08'")):
    simple = one(f"SELECT COUNT(*) FROM al WHERE h = 48 AND ks > 0 AND {w}")
    rule = one(f"SELECT COUNT(*) FROM al WHERE h = 48 AND k > 0 AND {w}")
    row(label, simple, rule, 100.0 * (1 - rule / simple))

# ---------------------------------------------------------------------
# B. 기준까지 거리 d(반올림 전)와 손님 단위 95% 범위
# ---------------------------------------------------------------------
print("\n## B1 쌍 단위(7일, D1·V2-1·V1-1·V3-4)")
dline("쌍 24시간 전체", dist("pw", "TRUE", "w7", "pend"))
dline("쌍 48시간 전체", dist("pw", "TRUE", "w7", "pend", ha=48))
for lab, w in [("앞 기간", EARLY), ("뒤 기간", LATE)] + [(f"{x}월", f"m = '{x}'") for x in M]:
    dline(f"쌍 24시간 {lab}", dist("pw", w, "w7", "pend"))
dline("쌍 24시간 10-08 이후", dist("pw", "NOT wk1", "w7", "pend"))
for c in ("0.001", "0.01", "0.05"):
    dline(f"쌍 24시간 상위 {float(c) * 100:g}% 뺌", dist("pw", f"top_share > {c}", "w7", "pend"))
dline("쌍 24시간 손님 한 표", dist("vote", "TRUE", "y7", "n"))

print("\n## B2 쌍 단위 14일(V3-1, 2-13 전 담기)")
for y in ("w7", "w14"):
    dline(f"쌍 24시간 전체 {y}", dist("pw14", "TRUE", y, "pend"))
    dline(f"쌍 24시간 상위 1% 뺌 {y}", dist("pw14", "top_share > 0.01", y, "pend"))
for y in ("y7", "y14"):
    dline(f"쌍 24시간 손님 한 표 {y}", dist("vote14", "TRUE", y, "n"))

print("\n## B3 알림 단위(7일, D3·V7·V2-2·V1-2·V3-4)")
for y, lab in (("s7", "엄격"), ("l7", "느슨"), ("m7", "중간값")):
    dline(f"알림 {lab} 12시간 전체", dist("av", "TRUE", y, "n", ha=12))
    dline(f"알림 {lab} 24시간 전체", dist("av", "TRUE", y, "n"))
for y, lab in (("s7", "엄격"), ("m7", "중간값")):
    for pl, w in [("앞 기간", EARLY), ("뒤 기간", LATE)] + [(f"{x}월", f"m = '{x}'") for x in M]:
        dline(f"알림 {lab} 24시간 {pl}", dist("av", w, y, "n"))
for y, lab in (("s7", "엄격"), ("l7", "느슨"), ("m7", "중간값")):
    dline(f"알림 {lab} 24시간 10-08 이후", dist("av", "NOT wk1", y, "n"))
    for c in ("0.01", "0.05"):
        dline(f"알림 {lab} 24시간 상위 {float(c) * 100:g}% 뺌", dist("av", f"top_share > {c}", y, "n"))

print("\n## B4 알림 단위 14일(V3-1, 발송 2-16 전)")
for y, lab in (("s7", "엄격 7일"), ("s14", "엄격 14일"), ("l7", "느슨 7일"), ("l14", "느슨 14일"), ("m7", "중간값 7일"), ("m14", "중간값 14일")):
    dline(f"알림 {lab} 24시간", dist("av", W16, y, "n"))

print("\n## B5 결론 ④ 배수(엄격, 48시간, 11월 이후)와 95% 범위")
for label, w in (("전체", "TRUE"), ("상위1%뺌", "top_share > 0.01"), ("상위5%뺌", "top_share > 0.05")):
    N1, Y1, N0, Y0, rr, lo, hi = ratio_ci(w)
    print(f"{label}: 신호 있음 {Y1:,}/{N1:,} = {100 * Y1 / N1:.4f}%  없음 {Y0:,}/{N0:,} = {100 * Y0 / N0:.4f}%  "
          f"배수 {rr:.4f} ({lo:.4f} ~ {hi:.4f})")
r = con.execute("""
WITH u AS (SELECT user_id, COUNT(*) FILTER (WHERE ks > 0)::DOUBLE s, COUNT(*) FILTER (WHERE k > 0)::DOUBLE r
           FROM al WHERE h = 48 GROUP BY 1),
k AS (SELECT SUM(s) S, SUM(r) R, COUNT(*)::DOUBLE G FROM u),
f AS (SELECT (u.r - k.R / k.S * u.s) / k.S AS fr FROM u, k)
SELECT k.G, (SELECT COUNT(DISTINCT user_id) FROM av WHERE h = 48), 100 * (1 - k.R / k.S),
       100 * 1.96 * sqrt(k.G / (k.G - 1) * (SELECT SUM(fr * fr) FROM f)) FROM k""").fetchone()
print(f"② 48시간 알림 감소 {r[2]:.4f}% ± {r[3]:.4f} ({r[2] - r[3]:.4f} ~ {r[2] + r[3]:.4f}), "
      f"묶음 단위 = 새로 담은 상품이 있는 48시간 구간을 가진 손님 {int(r[0]):,}명(그중 알림을 받은 손님 {r[1]:,}명)")

# ---------------------------------------------------------------------
# C. H10 가격 구간(sql/13 13-1): 4등분은 경계값을 정하는 데만 쓰고, 구간은 경계로 나눈다
#    (NTILE로 정확히 4분의 1씩 자르면 경계 가격의 같은 가격 쌍이 두 구간으로 갈리고, 어느 쪽에 가는지가 줄 순서에 달린다)
# ---------------------------------------------------------------------
con.execute("""CREATE TABLE h10 AS
SELECT price_first AS price, coalesce(least(fs, fsim) < cart_time + INTERVAL 48 HOUR + INTERVAL 7 DAY, false) AS w
FROM ct WHERE cart_time < TIMESTAMP '2020-02-20' AND price_first > 0
  AND (least(fs, fsim, fr) IS NULL OR least(fs, fsim, fr) >= cart_time + INTERVAL 48 HOUR)""")
print("\n## C H10 가격 구간")
print("4등분(NTILE) 구간별 최소 ~ 최대 가격:", con.execute(
    "SELECT q, MIN(price), MAX(price) FROM (SELECT price, NTILE(4) OVER (ORDER BY price) q FROM h10) GROUP BY q ORDER BY q").fetchall())
print("경계 가격에 있는 쌍:", con.execute(
    "SELECT COUNT(*) FILTER (WHERE price = 1.73), COUNT(*) FILTER (WHERE price = 3.33), COUNT(*) FILTER (WHERE price = 5.56) FROM h10").fetchone())
g = con.execute("""SELECT CASE WHEN price <= 1.73 THEN 1 WHEN price <= 3.33 THEN 2 WHEN price <= 5.56 THEN 3 ELSE 4 END AS g,
    COUNT(*), 100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 100.0 * AVG(w::INT) FROM h10 GROUP BY 1 ORDER BY 1""").fetchall()
for r in g: row(r[0], r[1], r[2], r[3])
print(f"1구간 ÷ 4구간 = {g[0][3] / g[3][3]:.4f}배, 합계 {sum(r[1] for r in g):,}쌍")
for lab, o in (("같은 가격 안에서 낭비 쌍을 앞에 둘 때", "price, w DESC"), ("뒤에 둘 때", "price, w")):
    print(f"NTILE, {lab}:", [round(v, 4) for (v,) in con.execute(
        f"SELECT 100.0 * AVG(w::INT) FROM (SELECT w, NTILE(4) OVER (ORDER BY {o}) q FROM h10) GROUP BY q ORDER BY q").fetchall()])
print(f"\n끝 ({time.time() - t0:.0f}초)")

# ---------------------------------------------------------------------
# 결과 기록
# ---------------------------------------------------------------------
# 실행: 2026-11-10, 약 45초
# A. sql/24 ~ 27 결과 주석의 표 500칸과 모두 같음(반올림 차이 안)
# B. 기준까지 거리 d(반올림 전, %p) ± 95% 범위
#   쌍 24시간 전체 +0.4153 ± 0.1242 (+0.29 ~ +0.54), 48시간 -1.9457 ± 0.1273
#   쌍 24시간 기간·달: 앞 +0.36, 뒤 +0.52, 10월 +0.37, 11월 +0.58, 12월 +0.11 ± 0.26(0에 걸침), 1월 +0.63, 2월 +0.37
#   쌍 24시간 상위 0.1% 뺌 +0.30, 1% 뺌 -0.41, 5% 뺌 -1.31, 손님 한 표 -0.52
#   쌍 14일(2-13 전 담기) 24시간: 전체 +2.00, 1% 뺌 +0.90, 손님 한 표 +0.1052 ± 0.0529 (+0.05 ~ +0.16, 0을 넘지 않음)
#   알림 24시간 전체: 엄격 -0.2055 ± 0.0699 (-0.28 ~ -0.14), 느슨 -0.92 ± 0.06, 중간값 -0.49 ± 0.06
#   알림 12시간 전체: 엄격 +2.68 ± 0.07, 느슨 +1.18 ± 0.06, 중간값 +2.12 ± 0.06
#   알림 엄격 24시간 기간·달: 10월 -0.49 ± 0.11, 11월 +0.05 ± 0.16, 12월 -0.34 ± 0.16, 1월 +0.21 ± 0.16 (+0.06 ~ +0.37),
#     2월 -0.03 ± 0.18, 앞 -0.36 ± 0.08, 뒤 +0.11501 ± 0.11975 (-0.005 ~ +0.235), 10-08 이후 -0.02 ± 0.08
#   알림 엄격 24시간 큰손 제외: 상위 1% 뺌 -0.53, 5% 뺌 -0.93
#   알림 중간값 24시간 달별: 가장 가까운 달은 1월 -0.14 ± 0.14
#   알림 14일(발송 2-16 전) 24시간: 엄격 +1.20, 느슨 -0.31, 중간값 +0.57
#   ④ 배수 2.3648 (2.2963 ~ 2.4354), 상위 1% 뺌 2.1515, 5% 뺌 1.9511
#   ② 감소 18.3630% (18.2483 ~ 18.4776), 묶음 단위 손님 380,766명(그중 알림 받은 손님 305,103명)
# C. H10: 4등분 경계 1.73 / 3.33 / 5.56. 경계로 나누면 9.05 / 7.46 / 7.21 / 6.25%, 1.45배(합계 2,088,243쌍)
#    NTILE로 정확히 4분의 1씩 자르면 같은 가격 안 순서에 따라 1구간 8.74 ~ 9.37%, 4구간 5.84 ~ 6.50%로 달라진다

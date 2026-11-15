# =====================================================================
# 7단계: Tableau에 올릴 요약 표(CSV)를 원본 CSV에서 만든다
# 왜: Tableau Public은 PostgreSQL에 바로 붙지 못해 파일로 올려야 한다. 세 탭(결정 / 근거 / 품질)에
#     들어갈 숫자를 한 번에 만들고, 정의서·SQL 결과 주석과 같은지 함께 찍는다.
#     정의는 sql/16·18·20·21·28과 같다. 같은 초에 찍힌 기록은 원본 줄 순서로 순서를 정한다
#     (python/V4_검증값_대조.py, V3_몰아빼기_다시계산.py와 같은 방법).
# 만드는 파일(tableau/ 폴더, UTF-8):
#   결정_시점별_알아서산비율.csv   T마다 쌍 낭비율, 알림 엄격·느슨·중간값과 절반 기준선(Tableau 화면에서는 중간값을 별칭 "평균 구매 비율"로 보인다)
#   결정_조건별_기준거리.csv       검증 조건마다 "절반 기준까지 남은 거리"와 손님 단위 95% 범위(12·24·48시간)
#   결정_신호별.csv                48시간 알림(11월 이후)의 신호 2등급·3등급별 알림 수와 알아서 산 알림 수
#   근거_발송량.csv                단순 규칙 → 뺀 상품을 뺌 → 같은 카테고리 구매도 뺌(24·48시간)
#   품질_달별.csv                  달 × 행동마다 행 수, 가격 0·음수, 완전 중복, 빈 값
#   품질_0원알림.csv               48시간 알림 중 0원 상품만 든 알림(발송 달별)
#   품질_신호등.csv                정의서 4-2 규칙 6개 × 달: 화면에 보일 값과 판정(통과 / 경고)
#   그리고 다른 SQL 결과에서 옮겨 적는 표(정적_*.csv): 결론 숫자, 검증 성적표, A/B 설계, 뺀 상품, 코호트
# 거리 d = (T시간 값) − (1시간 값) ÷ 2 (%p). 0 이하면 절반 기준을 지킨다
# 실행: 프로젝트 폴더에서 python python/태블로_요약표.py  (duckdb 필요, 원본 CSV는 data/raw)
#       (인자 1 = 원본 CSV 폴더, 인자 2 = 임시 폴더, 인자 3 = 결과 폴더)
# 결과: 맨 아래 "결과 기록"에 적는다
# =====================================================================
import sys, time, csv, os
import duckdb

RAW = sys.argv[1] if len(sys.argv) > 1 else 'data/raw'
TMP = sys.argv[2] if len(sys.argv) > 2 else '.duckdb_tmp'
OUT = sys.argv[3] if len(sys.argv) > 3 else 'tableau'
os.makedirs(OUT, exist_ok=True)
t0 = time.time()
con = duckdb.connect()
con.execute("SET threads = 2")
con.execute("SET preserve_insertion_order = true")
con.execute(f"SET temp_directory = '{TMP}'")

def save(name, header, rows):
    with open(os.path.join(OUT, name), 'w', newline='', encoding='utf-8') as f:
        w = csv.writer(f)
        w.writerow(header)
        w.writerows(rows)
    print(f"  → {name} ({len(rows)}줄)", flush=True)

FILES = ["2019-Oct", "2019-Nov", "2019-Dec", "2020-Jan", "2020-Feb"]
MONTH = {"2019-Oct": "2019-10", "2019-Nov": "2019-11", "2019-Dec": "2019-12", "2020-Jan": "2020-01", "2020-Feb": "2020-02"}
COLS = ("{'event_time':'VARCHAR','event_type':'VARCHAR','product_id':'BIGINT','category_id':'BIGINT',"
        "'category_code':'VARCHAR','brand':'VARCHAR','price':'DOUBLE','user_id':'BIGINT','user_session':'VARCHAR'}")
con.execute("CREATE TABLE ev AS " + " UNION ALL ".join(
    f"SELECT '{MONTH[f]}' AS file_month, strptime(replace(event_time, ' UTC', ''), '%Y-%m-%d %H:%M:%S') AS event_time, "
    f"event_type, product_id, category_id, category_code, brand, price, user_id, user_session "
    f"FROM read_csv('{RAW}/{f}.csv', header = true, columns = {COLS})" for f in FILES))

# ---------------------------------------------------------------------
# 품질 탭: 달 × 행동 (sql/02 2-1·2-2, sql/21 21-1, sql/29 29-1과 같은 정의)
#   완전 중복 = 파일 안에서 시각·행동·상품·손님·접속·가격 여섯 칸이 모두 같은 행
# ---------------------------------------------------------------------
print("## 품질_달별")
q = con.execute("""
WITH d AS (SELECT file_month, event_type, COUNT(*) AS n FROM ev
           GROUP BY file_month, event_time, event_type, product_id, user_id, user_session, price)
SELECT a.file_month, a.event_type, a.n, a.zero, a.neg, a.sess_null, a.brand_null, a.code_null, d.dedup
FROM (SELECT file_month, event_type, COUNT(*) n, COUNT(*) FILTER (WHERE price = 0) zero, COUNT(*) FILTER (WHERE price < 0) neg,
             COUNT(*) FILTER (WHERE user_session IS NULL) sess_null, COUNT(*) FILTER (WHERE brand IS NULL) brand_null,
             COUNT(*) FILTER (WHERE category_code IS NULL) code_null
      FROM ev GROUP BY 1, 2) a
JOIN (SELECT file_month, event_type, COUNT(*) dedup FROM d GROUP BY 1, 2) d USING (file_month, event_type)
ORDER BY 1, 2""").fetchall()
KO = {"view": "조회", "cart": "담기", "remove_from_cart": "빼기", "purchase": "구매"}
save("품질_달별.csv",
     ["달", "행동", "행 수", "가격 0 행", "가격 음수 행", "접속 빈 값 행", "브랜드 빈 값 행", "카테고리 이름 빈 값 행",
      "중복 제거 뒤 행 수", "군더더기 중복 행"],
     [[r[0], KO[r[1]], r[2], r[3], r[4], r[5], r[6], r[7], r[8], r[2] - r[8]] for r in q])
for m in MONTH.values():
    rs = [r for r in q if r[0] == m]
    n = sum(r[2] for r in rs)
    print(f"  {m}: 행 {n:,}, 가격 0 이하 {100 * sum(r[3] + r[4] for r in rs) / n:.2f}%, 접속 빈 값 {sum(r[5] for r in rs):,}, "
          f"브랜드 빈 값 {100 * sum(r[6] for r in rs) / n:.1f}%, 카테고리 이름 빈 값 {100 * sum(r[7] for r in rs) / n:.1f}%, "
          + ", ".join(f"{KO[r[1]]} 중복 {100 * (r[2] - r[8]) / r[2]:.1f}%" for r in rs))
for et in ("remove_from_cart", "cart", "view", "purchase"):
    print(f"  {KO[et]} 군더더기 합계 {sum(r[2] - r[8] for r in q if r[1] == et):,}")

# ---------------------------------------------------------------------
# 품질_신호등.csv: 정의서 4-2 규칙 6개 × 달. 화면에 보일 값과 판정(통과 / 경고)을 미리 계산한다
#   규칙 1은 원본 파일의 줄 수(줄바꿈 수, 마지막 줄에 줄바꿈이 없으면 +1)에서 제목 줄 1을 뺀 값과 적재 행 수를 비교한다
# ---------------------------------------------------------------------
print("\n## 품질_신호등")
def raw_rows(path):
    n, last = 0, b"\n"
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 24), b""):
            n += chunk.count(b"\n"); last = chunk[-1:]
    return n + (0 if last == b"\n" else 1) - 1
RULES = [(1, "적재 행 수 = 원본 줄 수 − 1", "1행이라도 다르면"),
         (2, "가격 0 이하 비율", "0.5% 초과"),
         (3, "접속 빈 값 비율", "0.1% 초과"),
         (4, "브랜드 빈 값 비율", "35% 미만 또는 50% 초과"),
         (5, "카테고리 이름 빈 값 비율", "97% 미만 또는 99.5% 초과"),
         (6, "완전 중복 비율(빼기 / 담기 / 조회·구매)", "빼기 20% 미만·30% 초과 / 담기 5% 초과 / 조회·구매 0.5% 초과")]
rows = []
for f in FILES:
    m = MONTH[f]; rs = [r for r in q if r[0] == m]; n = sum(r[2] for r in rs)
    by = {r[1]: r for r in rs}
    dup = lambda et: 100 * (by[et][2] - by[et][8]) / by[et][2]
    raw = raw_rows(f"{RAW}/{f}.csv")
    price = 100 * sum(r[3] + r[4] for r in rs) / n
    sess = 100 * sum(r[5] for r in rs) / n
    brand = 100 * sum(r[6] for r in rs) / n
    code = 100 * sum(r[7] for r in rs) / n
    drem, dcart, dvp = dup("remove_from_cart"), dup("cart"), max(dup("view"), dup("purchase"))
    vals = {1: (f"{n:,}행", raw == n),
            2: (f"{price:.2f}%", price <= 0.5),
            3: (f"{sess:.2f}%", sess <= 0.1),
            4: (f"{brand:.1f}%", 35 <= brand <= 50),
            5: (f"{code:.1f}%", 97 <= code <= 99.5),
            6: (f"{drem:.1f} / {dcart:.1f} / {dvp:.1f}%", 20 <= drem <= 30 and dcart <= 5 and dvp <= 0.5)}
    for no, name, crit in RULES:
        v, ok = vals[no]
        rows.append([no, name, crit, m, v, "통과" if ok else "경고"])
    print(f"  {m}: 원본 {raw:,}행 / 적재 {n:,}행, " + ", ".join(f"{no}번 {vals[no][0]} {'통과' if vals[no][1] else '경고'}" for no, _, _ in RULES))
save("품질_신호등.csv", ["순서", "규칙", "경고 기준", "달", "값", "판정"], rows)

# ---------------------------------------------------------------------
# 분석 재료 (V4_검증값_대조.py, V3_몰아빼기_다시계산.py와 같음)
# ---------------------------------------------------------------------
con.execute("CREATE TABLE ev2 AS SELECT event_time, event_type, product_id, category_id, user_id, user_session, price FROM ev")  # 원본 줄 순서 그대로
con.execute("DROP TABLE ev")
con.execute("CREATE TABLE buys AS SELECT user_id, product_id, category_id, event_time FROM ev2 WHERE event_type = 'purchase'")
con.execute("CREATE TABLE rems AS SELECT user_id, product_id, event_time FROM ev2 WHERE event_type = 'remove_from_cart'")
con.execute("CREATE TABLE carts AS SELECT user_id, event_time, user_session, rowid AS rid FROM ev2 WHERE event_type = 'cart'")
con.execute("CREATE TABLE sess AS SELECT user_id, user_session, MIN(event_time) AS s0 FROM ev2 "
            "WHERE user_session IS NOT NULL GROUP BY 1, 2")
con.execute("""
CREATE TABLE pairs AS
SELECT user_id, product_id, MIN(event_time) AS cart_time, MIN(category_id) AS cat_min,
       arg_min_null(category_id, (event_time, rowid)) AS cat_first,
       arg_min_null(price, (event_time, rowid)) AS price_first
FROM ev2 WHERE event_type = 'cart' GROUP BY 1, 2
""")
con.execute("DROP TABLE ev2")
con.execute("CREATE TABLE heavy AS SELECT user_id, cume_dist() OVER (ORDER BY COUNT(*) DESC) AS top_share "
            "FROM pairs GROUP BY user_id")
# 몰아서 빼기 표시(sql/05 5-2·sql/28 28-0): (손님, 상품, 시각)을 하나로 합친 뒤 (시각, 상품) 순서로 묶는다
con.execute("CREATE TABLE rd AS SELECT DISTINCT user_id, product_id, event_time FROM rems")
con.execute("""
CREATE TABLE bursts AS
WITH g AS (SELECT *, epoch(event_time) - epoch(lag(event_time) OVER (PARTITION BY user_id ORDER BY event_time, product_id)) AS gap
           FROM rd),
b AS (SELECT user_id, product_id, event_time,
             SUM(CASE WHEN gap IS NULL OR gap > 0 THEN 1 ELSE 0 END) OVER w AS g0,
             SUM(CASE WHEN gap IS NULL OR gap > 2 THEN 1 ELSE 0 END) OVER w AS g2,
             SUM(CASE WHEN gap IS NULL OR gap > 5 THEN 1 ELSE 0 END) OVER w AS g5
      FROM g WINDOW w AS (PARTITION BY user_id ORDER BY event_time, product_id ROWS UNBOUNDED PRECEDING)),
s0 AS (SELECT user_id, g0, COUNT(DISTINCT product_id) >= 2 AS multi FROM b GROUP BY 1, 2),
s2 AS (SELECT user_id, g2, COUNT(DISTINCT product_id) >= 2 AS multi FROM b GROUP BY 1, 2),
s5 AS (SELECT user_id, g5, COUNT(DISTINCT product_id) >= 2 AS multi FROM b GROUP BY 1, 2)
SELECT b.user_id, b.product_id, b.event_time, s0.multi AS bulk0, s2.multi AS bulk2, s5.multi AS bulk5
FROM b JOIN s0 USING (user_id, g0) JOIN s2 USING (user_id, g2) JOIN s5 USING (user_id, g5)""")

def first_times(name, cat, days):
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
    SELECT p.user_id, p.product_id, p.cart_time, p.price_first, s.t AS fs, c.t AS fsim, r.t AS fr,
           coalesce(bu.bulk0, false) AS k0, coalesce(bu.bulk2, false) AS k2, coalesce(bu.bulk5, false) AS k5
    FROM pairs p LEFT JOIN s USING (user_id, product_id) LEFT JOIN c USING (user_id, product_id)
                 LEFT JOIN r USING (user_id, product_id)
                 LEFT JOIN bursts bu ON bu.user_id = p.user_id AND bu.product_id = p.product_id AND bu.event_time = r.t
    """)

first_times("ct", "cat_min", 10)     # cart_times (D1)
first_times("pt", "cat_first", 30)   # pair_times (D3)
print(f"재료 준비 ({time.time() - t0:.0f}초)", flush=True)

# 정의 다섯 개(sql/28): 기본 / 분류 순서 / 몰아서 0·2·5초
def cond(s):
    pend = lambda fr: f"(least(fs, fsim, {fr}) IS NULL OR least(fs, fsim, {fr}) >= {s})"
    return {
        "p_base": pend("fr"),
        "p_b0": pend("CASE WHEN k0 THEN NULL ELSE fr END"),
        "p_b2": pend("CASE WHEN k2 THEN NULL ELSE fr END"),
        "p_b5": pend("CASE WHEN k5 THEN NULL ELSE fr END"),
        "p_nosim": f"(least(fs, fr) IS NULL OR least(fs, fr) >= {s})",          # 같은 카테고리 구매를 끝으로 안 침(sql/20 20-3)
        "w_base": f"coalesce(least(fs, fsim) < {s} + INTERVAL 7 DAY, false)",
        "w14": f"coalesce(least(fs, fsim) < {s} + INTERVAL 14 DAY, false)",
        "w_prio": f"(coalesce(fs < {s} + INTERVAL 7 DAY, false) OR (coalesce(fsim < {s} + INTERVAL 7 DAY, false) "
                  f"AND (fr IS NULL OR fr >= {s} + INTERVAL 7 DAY)))",
    }

# ---------------------------------------------------------------------
# 쌍 단위: (손님, 담은 달, 10월 첫 주 여부, T)마다 대기 쌍과 낭비 쌍, 정의별
# ---------------------------------------------------------------------
TP = [1, 3, 4, 6, 10, 12, 24, 48, 72]
c = cond("(p.cart_time + to_hours(t.h))")
con.execute(f"""
CREATE TABLE pw AS
SELECT p.user_id, strftime(p.cart_time, '%m') AS m, p.cart_time < TIMESTAMP '2019-10-08' AS wk1, t.h, hv.top_share,
       COUNT(*) FILTER (WHERE {c['p_base']}) AS pend,  COUNT(*) FILTER (WHERE {c['p_base']} AND {c['w_base']}) AS w7,
       COUNT(*) FILTER (WHERE {c['p_base']} AND {c['w_prio']}) AS w_prio,
       COUNT(*) FILTER (WHERE {c['p_b0']}) AS pend_b0, COUNT(*) FILTER (WHERE {c['p_b0']} AND {c['w_base']}) AS w_b0,
       COUNT(*) FILTER (WHERE {c['p_b2']}) AS pend_b2, COUNT(*) FILTER (WHERE {c['p_b2']} AND {c['w_base']}) AS w_b2,
       COUNT(*) FILTER (WHERE {c['p_b5']}) AS pend_b5, COUNT(*) FILTER (WHERE {c['p_b5']} AND {c['w_base']}) AS w_b5
FROM ct p CROSS JOIN (SELECT unnest({TP}) AS h) t JOIN heavy hv USING (user_id)
WHERE p.cart_time < TIMESTAMP '2020-02-20'
GROUP BY 1, 2, 3, 4, 5
""")
c = cond("(p.cart_time + to_hours(t.h))")
con.execute(f"""
CREATE TABLE pw14 AS
SELECT p.user_id, t.h, COUNT(*) FILTER (WHERE {c['p_base']}) AS pend,
       COUNT(*) FILTER (WHERE {c['p_base']} AND {c['w14']}) AS w14
FROM pt p CROSS JOIN (SELECT unnest({TP}) AS h) t
WHERE p.cart_time < TIMESTAMP '2020-02-13'
GROUP BY 1, 2
""")
con.execute("CREATE TABLE vote AS SELECT user_id, h, 1 AS n, SUM(w7)::DOUBLE / SUM(pend) AS y FROM pw "
            "GROUP BY 1, 2 HAVING SUM(pend) > 0")
print(f"쌍 단위 준비 ({time.time() - t0:.0f}초)", flush=True)

# ---------------------------------------------------------------------
# 알림 단위: T시간 구간, 발송 = 마지막 담기 + T, 그 구간에 처음 담은 상품. 정의별 남은 상품 n과 알아서 산 상품 b
# ---------------------------------------------------------------------
TA = [1, 4, 12, 24, 48]
con.execute("""CREATE TABLE al (h INT, user_id BIGINT, ep BIGINT, ep_start TIMESTAMP, ep_end TIMESTAMP, send_time TIMESTAMP,
    last_session VARCHAR, n_simple BIGINT, n_nosim BIGINT, n_base BIGINT, b_base BIGINT, b14 BIGINT, b_prio BIGINT,
    n_b0 BIGINT, b_b0 BIGINT, n_b2 BIGINT, b_b2 BIGINT, n_b5 BIGINT, b_b5 BIGINT, n_zero BIGINT)""")
c = cond("e.send_time")
for h in TA:
    con.execute("DROP TABLE IF EXISTS eps")
    con.execute(f"""
    CREATE TABLE eps AS
    WITH c AS (SELECT user_id, event_time, user_session, rid,
                      event_time - lag(event_time) OVER (PARTITION BY user_id ORDER BY event_time, rid) AS gap FROM carts),
         e AS (SELECT *, SUM(CASE WHEN gap IS NULL OR gap >= INTERVAL {h} HOUR THEN 1 ELSE 0 END)
                           OVER (PARTITION BY user_id ORDER BY event_time, rid ROWS UNBOUNDED PRECEDING) AS ep FROM c)
    SELECT user_id, ep, MIN(event_time) AS ep_start, MAX(event_time) AS ep_end, MAX(event_time) + INTERVAL {h} HOUR AS send_time,
           arg_max_null(user_session, (event_time, rid)) AS last_session
    FROM e GROUP BY 1, 2""")
    con.execute(f"""
    INSERT INTO al
    SELECT {h}, e.user_id, e.ep, e.ep_start, e.ep_end, e.send_time, e.last_session,
           COUNT(*) FILTER (WHERE fs IS NULL OR fs >= e.send_time),
           COUNT(*) FILTER (WHERE {c['p_nosim']}),
           COUNT(*) FILTER (WHERE {c['p_base']}), COUNT(*) FILTER (WHERE {c['p_base']} AND {c['w_base']}),
           COUNT(*) FILTER (WHERE {c['p_base']} AND {c['w14']}),
           COUNT(*) FILTER (WHERE {c['p_base']} AND {c['w_prio']}),
           COUNT(*) FILTER (WHERE {c['p_b0']}), COUNT(*) FILTER (WHERE {c['p_b0']} AND {c['w_base']}),
           COUNT(*) FILTER (WHERE {c['p_b2']}), COUNT(*) FILTER (WHERE {c['p_b2']} AND {c['w_base']}),
           COUNT(*) FILTER (WHERE {c['p_b5']}), COUNT(*) FILTER (WHERE {c['p_b5']} AND {c['w_base']}),
           COUNT(*) FILTER (WHERE {c['p_base']} AND p.price_first <= 0)
    FROM eps e JOIN pt p ON p.user_id = e.user_id AND p.cart_time >= e.ep_start AND p.cart_time <= e.ep_end
    WHERE e.send_time < TIMESTAMP '2020-02-23'
    GROUP BY 1, 2, 3, 4, 5, 6, 7""")

# 정의마다 한 줄씩 펼친 알림 표: s = 하나라도 삼(엄격), l = 전부 삼(느슨), mid = 산 비율(중간값)
DEFS = [("기본", "n_base", "b_base"), ("분류 순서 바꿈", "n_base", "b_prio"), ("몰아서 빼기 0초", "n_b0", "b_b0"),
        ("몰아서 빼기 2초", "n_b2", "b_b2"), ("몰아서 빼기 5초", "n_b5", "b_b5"), ("14일 동안 지켜봄", "n_base", "b14")]
con.execute("CREATE TABLE av (def VARCHAR, h INT, user_id BIGINT, m VARCHAR, wk1 BOOLEAN, top_share DOUBLE, "
            "send_time TIMESTAMP, n INT, s INT, l INT, mid DOUBLE)")
for name, n, b in DEFS:
    con.execute(f"""INSERT INTO av SELECT '{name}', h, al.user_id, strftime(ep_start, '%m'), ep_start < TIMESTAMP '2019-10-08',
        hv.top_share, send_time, 1, ({b} > 0)::INT, ({b} = {n})::INT, {b}::DOUBLE / {n}
        FROM al JOIN heavy hv USING (user_id) WHERE {n} > 0""")
print(f"알림 단위 준비 ({time.time() - t0:.0f}초)", flush=True)

# ---------------------------------------------------------------------
# 계산 도구: 거리 d와 손님 단위 95% 범위 (sql/30, V4_검증값_대조.py와 같은 방법)
# ---------------------------------------------------------------------
def dist(tbl, where, y, n, ha, hb=1):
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

# ---------------------------------------------------------------------
# 결정_시점별_알아서산비율.csv: 전체 기간, 기본 정의
# ---------------------------------------------------------------------
print("\n## 결정_시점별")
rows = []
pr = dict(con.execute("SELECT h, 100.0 * SUM(w7) / SUM(pend) FROM pw GROUP BY h").fetchall())
for h in TP:
    rows.append(["쌍 단위", "낭비율", h, round(pr[h], 4), round(pr[1] / 2, 4), round(pr[h] - pr[1] / 2, 4)])
ar = {r[0]: r[1:] for r in con.execute(
    "SELECT h, COUNT(*), 100.0 * AVG(s), 100.0 * AVG(l), 100.0 * AVG(mid) FROM av WHERE def = '기본' GROUP BY h").fetchall()}
for j, lab in enumerate(("엄격(하나라도 삼)", "느슨(전부 삼)", "중간값(산 비율 평균)")):
    for h in TA:
        v, v1 = ar[h][j + 1], ar[1][j + 1]
        rows.append(["알림 단위", lab, h, round(v, 4), round(v1 / 2, 4), round(v - v1 / 2, 4)])
save("결정_시점별_알아서산비율.csv", ["단위", "기준", "T(시간)", "알아서 산 비율(%)", "절반 기준선(%)", "기준까지 거리(%p)"], rows)
print("  쌍:", {h: round(pr[h], 2) for h in TP})
for h in TA:
    print(f"  알림 {h}시간: {ar[h][0]:,}통, 엄격 {ar[h][1]:.2f} 느슨 {ar[h][2]:.2f} 중간값 {ar[h][3]:.2f}")

# ---------------------------------------------------------------------
# 결정_조건별_기준거리.csv
# ---------------------------------------------------------------------
print("\n## 결정_조건별", flush=True)
M = [("10", "10월"), ("11", "11월"), ("12", "12월"), ("01", "1월"), ("02", "2월")]
COND = ([("전체", "기본", "TRUE")] + [("기간", lab, f"m = '{x}'") for x, lab in M]
        + [("기간", "앞 기간(10 ~ 12월)", "m IN ('10', '11', '12')"), ("기간", "뒤 기간(1 ~ 2월)", "m IN ('01', '02')"),
           ("기간", "10월 첫 주 뺌", "NOT wk1"),
           ("큰손", "상위 1% 손님 뺌", "top_share > 0.01"), ("큰손", "상위 5% 손님 뺌", "top_share > 0.05")])
PAIR_DEF = [("정의", "분류 순서 바꿈", "w_prio", "pend"), ("정의", "몰아서 빼기 0초", "w_b0", "pend_b0"),
            ("정의", "몰아서 빼기 2초", "w_b2", "pend_b2"), ("정의", "몰아서 빼기 5초", "w_b5", "pend_b5")]
rows = []
def add(grp, lab, unit, meas, h, r):
    v1, v2, d, pm = r
    rows.append([grp, lab, unit, meas, h, round(v2, 4), round(v1 / 2, 4), round(d, 4), round(d - pm, 4), round(d + pm, 4)])
for h in (12, 24, 48):
    for grp, lab, w in COND:
        add(grp, lab, "쌍 단위", "낭비율", h, dist("pw", w, "w7", "pend", h))
    add("큰손", "손님 한 명 = 한 표", "쌍 단위", "낭비율", h, dist("vote", "TRUE", "y", "n", h))
    add("정의", "14일 동안 지켜봄", "쌍 단위", "낭비율", h, dist("pw14", "TRUE", "w14", "pend", h))
    for grp, lab, y, n in PAIR_DEF:
        add(grp, lab, "쌍 단위", "낭비율", h, dist("pw", "TRUE", y, n, h))
    for y, meas in (("s", "엄격(하나라도 삼)"), ("l", "느슨(전부 삼)"), ("mid", "중간값(산 비율 평균)")):
        for grp, lab, w in COND:
            add(grp, lab, "알림 단위", meas, h, dist("av", f"def = '기본' AND {w}", y, "n", h))
        add("정의", "14일 동안 지켜봄", "알림 단위", meas, h,
            dist("av", "def = '14일 동안 지켜봄' AND send_time < TIMESTAMP '2020-02-16'", y, "n", h))
        for name, _, _ in DEFS[1:5]:
            add("정의", name, "알림 단위", meas, h, dist("av", f"def = '{name}'", y, "n", h))
    print(f"  {h}시간 끝 ({time.time() - t0:.0f}초)", flush=True)
# 흩뿌림: 점 그래프에서 같은 T의 점이 겹치지 않게 옆으로 비키는 값(−0.5 ~ 0.5, 순서로 정해지는 고정값, 의미 없음)
cnt = {}
for r in rows:
    j = cnt.get(r[4], 0); cnt[r[4]] = j + 1
    r.append(round((j * 37) % 61 / 61 - 0.5, 4))
save("결정_조건별_기준거리.csv",
     ["묶음", "조건", "단위", "기준", "T(시간)", "알아서 산 비율(%)", "절반 기준선(%)", "기준까지 거리(%p)", "95% 범위 아래(%p)", "95% 범위 위(%p)",
      "흩뿌림"],
     rows)
for h in (12, 24, 48):
    sub = [r for r in rows if r[4] == h]
    print(f"  {h}시간: 조건 {len(sub)}개 중 거리 0 이하 {sum(r[7] <= 0 for r in sub)}개, 95% 범위 위 끝까지 0 이하 {sum(r[9] <= 0 for r in sub)}개, "
          f"거리 {min(r[7] for r in sub):+.2f} ~ {max(r[7] for r in sub):+.2f}")
    for r in sub:
        if r[7] > 0 or r[9] > 0:
            print(f"    넘김/걸침: {r[1]} {r[2]} {r[3]} {r[7]:+.4f} ({r[8]:+.4f} ~ {r[9]:+.4f})")

# ---------------------------------------------------------------------
# 결정_신호별.csv: 48시간 알림, 11월 이후 시작(sql/16 16-7)
# ---------------------------------------------------------------------
print("\n## 결정_신호별")
q = con.execute("""
WITH a AS (SELECT a.*,
       EXISTS (SELECT 1 FROM sess x WHERE x.user_id = a.user_id AND x.s0 > a.ep_end AND x.s0 < a.send_time
                 AND x.user_session <> a.last_session) AS ret,
       EXISTS (SELECT 1 FROM buys x WHERE x.user_id = a.user_id
                 AND x.event_time >= a.ep_start - INTERVAL 30 DAY AND x.event_time < a.ep_start) AS bb
       FROM al a WHERE a.h = 48 AND a.n_base > 0 AND a.ep_start >= TIMESTAMP '2019-11-01')
SELECT ret::INT + bb::INT AS k, COUNT(*), COUNT(*) FILTER (WHERE b_base > 0), COUNT(*) FILTER (WHERE b_base = n_base)
FROM a GROUP BY 1 ORDER BY 1 DESC""").fetchall()
LAB3 = {2: "높음(돌아옴 + 최근 구매)", 1: "중간(둘 중 하나)", 0: "낮음(신호 없음)"}
rows = [["신호 있음" if k > 0 else "신호 없음", LAB3[k], n, s, l] for k, n, s, l in q]
save("결정_신호별.csv", ["2등급", "3등급", "알림 수", "알아서 산 알림(엄격)", "알아서 산 알림(느슨)"], rows)
y1 = [r for r in rows if r[0] == "신호 있음"]; y0 = [r for r in rows if r[0] == "신호 없음"]
N1, S1, N0, S0 = sum(r[2] for r in y1), sum(r[3] for r in y1), sum(r[2] for r in y0), sum(r[3] for r in y0)
for r in rows: print(f"  {r[1]}: {r[2]:,}통, 엄격 {100 * r[3] / r[2]:.2f}%")
print(f"  신호 있음 {S1:,}/{N1:,} = {100 * S1 / N1:.2f}%, 없음 {S0:,}/{N0:,} = {100 * S0 / N0:.2f}%, {(S1 / N1) / (S0 / N0):.4f}배")

# ---------------------------------------------------------------------
# 근거_발송량.csv: sql/18(단순 vs 우리), sql/20 20-3(같은 카테고리 구매를 끝으로 안 침)
# ---------------------------------------------------------------------
print("\n## 근거_발송량")
rows = []
for h in (24, 48):
    s_, x_, o_ = con.execute(f"SELECT COUNT(*) FILTER (WHERE n_simple > 0), COUNT(*) FILTER (WHERE n_nosim > 0), "
                             f"COUNT(*) FILTER (WHERE n_base > 0) FROM al WHERE h = {h}").fetchone()
    rows += [[h, 1, "단순 규칙(그 상품을 아직 안 산 상품이 있으면 보냄)", s_, 0.0],
             [h, 2, "+ 손님이 뺀 상품은 뺌", x_, round(100 * (1 - x_ / s_), 4)],
             [h, 3, "+ 같은 카테고리 다른 상품을 산 상품도 뺌(우리 규칙)", o_, round(100 * (1 - o_ / s_), 4)]]
    print(f"  {h}시간: {s_:,} → {x_:,} → {o_:,} (감소 {100 * (1 - x_ / s_):.2f}% → {100 * (1 - o_ / s_):.2f}%)")
save("근거_발송량.csv", ["T(시간)", "순서", "규칙", "알림 수", "단순 규칙보다 줄어든 비율(%)"], rows)

# ---------------------------------------------------------------------
# 품질_0원알림.csv: 48시간 알림 중 남은 상품이 모두 0원 이하인 알림(sql/21 21-2)
# ---------------------------------------------------------------------
print("\n## 품질_0원알림")
q = con.execute("""SELECT strftime(send_time, '%Y-%m'), COUNT(*), COUNT(*) FILTER (WHERE n_zero > 0), COUNT(*) FILTER (WHERE n_zero = n_base)
    FROM al WHERE h = 48 AND n_base > 0 GROUP BY 1 ORDER BY 1""").fetchall()
rows = [[m, n, z, o, round(100 * o / n, 4)] for m, n, z, o in q]
save("품질_0원알림.csv", ["발송 달", "48시간 알림", "0원 상품이 든 알림", "0원 상품만 든 알림", "0원 상품만 든 비율(%)"], rows)
tn, tz, to = sum(r[1] for r in rows), sum(r[2] for r in rows), sum(r[3] for r in rows)
for r in rows: print(f"  {r[0]}: {r[1]:,} / {r[2]:,} / {r[3]:,} / {100 * r[3] / r[1]:.2f}%")
print(f"  전체: {tn:,} / {tz:,} / {to:,} / {100 * to / tn:.2f}%")

# ---------------------------------------------------------------------
# 다른 SQL 결과에서 옮겨 적는 표(정적). 값은 출처 파일의 결과 주석과 정의서에 있는 그대로
# ---------------------------------------------------------------------
save("정적_결론숫자.csv", ["순서", "칸", "대표값", "범위 아래", "범위 위", "단위", "한 줄 설명", "범위 설명", "출처"], [
    [1, "알림 감소", 18.4, 12.6, 21.7, "%", "담기·구매 기록만 보는 단순 규칙보다 알림이 덜 나간다",
     "아래 끝: 몰아서 빼기를 손님의 결정으로 보지 않을 때(V3-6), 위 끝: 11월(V2-3)", "sql/18, sql/24, sql/28"],
    [2, "알아서 산 비율", 4.66, 2.9, 6.8, "%", "알림에 담긴 상품 중 알림 없이도 산 상품의 비율(평균)",
     "아래 끝: 상위 5% 큰손을 뺄 때(V1-2), 위 끝: 7일 대신 14일 동안 지켜볼 때(V3-1)", "sql/16, sql/25, sql/26"],
    [3, "신호 있는 손님", 2.36, 1.95, 2.67, "배", "다시 접속했거나 최근 30일 안에 산 손님은 알아서 산 알림 비율이 높다",
     "아래 끝: 상위 5% 큰손을 뺄 때(V1-2), 위 끝: '다시 접속'을 확인용 정의로 바꿀 때(V3-7)", "sql/16, sql/25, sql/28"],
    [4, "보낼 시점", 48, None, None, "시간", "마지막 담기 뒤 48시간 동안 새로 안 담으면 보낸다",
     "48시간은 모든 검증 조건에서 절반 기준을 지키고, 24시간은 조건에 따라 넘나든다", "결정_조건별_기준거리.csv"],
])
save("정적_검증성적표.csv", ["번호", "결론", "판정", "검증 뒤"], [
    ["①", "48시간에 보낸다", "조건부", "48시간은 모든 조건에서 버팀. 24시간은 조건에 따라 넘나듦"],
    ["②", "알림 18.4% 감소", "버팀", "12.6 ~ 21.7%"],
    ["③", "알아서 산 비율 3.2 ~ 5.6%", "고침", "대표값을 평균 구매 비율 4.66%로(범위 2.9 ~ 6.8%)"],
    ["④", "신호 있음 2.4배", "버팀", "1.95 ~ 2.67배"],
    ["⑤", "첫 장바구니를 버린 손님은 덜 돌아온다(약 2배)", "버팀", "1.92 ~ 2.04배"],
])  # 정의서 9-0과 같은 판정. ⑤의 범위는 달별 배수(11월 8주 · 12월 8주 · 1월 4주)
save("정적_AB설계.csv", ["순서", "항목", "값", "출처"], [
    [1, "그룹", "대조군 / 4시간 / 24시간 / 48시간", "정의서 10-1"],
    [2, "잡을 효과", "상대 10% 이상", "정의서 10-5"],
    [3, "그룹당 인원", "첫 장바구니 손님 22,784명 · 그 밖의 손님 7,484명", "sql/23, python/AB_설계_계산.py"],
    [4, "끝내는 기준", "두 층 모두 목표 인원이 찰 때까지(약 3.4개월)", "정의서 10-5, 14절 11번"],
    [5, "중간 점검", "1.2개월·1.8개월에 2번, 해로운 그룹은 일찍 멈춤", "정의서 10-6"],
    [6, "이 데이터로 알 수 없었던 것 1", "알림이 실제로 구매를 늘리는지", "정의서 1절"],
    [7, "이 데이터로 알 수 없었던 것 2", "24 ~ 48시간 사이에 상품을 빼고 떠나는 3.4%(76,432쌍)에게 더 일찍 보내면 통하는지", "정의서 2-4, sql/31"],
])
save("정적_뺀상품.csv", ["쌍", "그 상품을 산 비율(%)", "같은 카테고리 다른 상품을 산 비율(%)", "출처"], [
    ["손님이 뺀 상품", 1.26, 6.32, "sql/19"],
    ["남아 있는 상품(대기 쌍)", 5.06, 2.43, "sql/19"],
])
save("정적_코호트.csv", ["항목", "값", "출처"], [
    ["첫 장바구니 뒤 7일 안에 안 산 손님 중 그 뒤 8주 동안 아무것도 안 산 비율", "93 ~ 95%", "sql/22"],
    ["8주 안에 다시 산 비율: 산 손님 vs 버린 손님(11월)", "13.61% vs 7.08% (1.92배)", "sql/22"],
])
print(f"\n끝 ({time.time() - t0:.0f}초)")

# ---------------------------------------------------------------------
# 결과 기록
# ---------------------------------------------------------------------
# 실행: 2026-11-11, 약 105초
# 품질_달별: 행 수 4,102,283 / 4,635,837 / 3,533,286 / 4,264,752 / 4,156,682 (정의서 3-1과 같음)
#   가격 0 이하 0.15 / 0.25 / 0.22 / 0.18 / 1.72%, 브랜드 빈 값 40.4 ~ 43.9%, 카테고리 이름 빈 값 98.1 ~ 98.4%,
#   접속 빈 값 637 ~ 1,314행 (sql/02 2-1, 정의서 4-1과 같음)
#   군더더기 중복 빼기 991,820 / 담기 115,342 / 조회 1,031 / 구매 905 (sql/02 2-2와 같음)
#   달별 중복 비율: 빼기 24.2 / 24.2 / 25.3 / 25.2 / 25.8%, 담기 2.3 / 1.7 / 1.7 / 1.7 / 2.6%, 조회·구매 0.0 ~ 0.1%
#     (빼기는 sql/29 29-1과 같음)
# 결정_시점별: 쌍 1시간 18.86 → 24시간 9.85 → 48시간 7.48% (D1과 같음)
#   알림 엄격 15.95 / 12.93 / 10.65 / 7.77 / 5.57%, 느슨 11.35 / 8.67 / 6.86 / 4.76 / 3.21% (sql/16 16-6과 같음)
#   알림 중간값 14.22 / 11.33 / 9.23 / 6.62 / 4.66% (1·4·12시간은 이 파일에서 처음 적는 값, 24·48시간은 정의서 D3와 같음)
# 결정_조건별: 65개 조건(쌍 1 + 알림 3기준 × 기본·기간 8·큰손 2·14일·정의 4, 쌍만 손님 한 표)
#   12시간: 0개가 기준을 지킴(거리 +0.52 ~ +4.71)
#   24시간: 46개가 기준을 지킴(거리 −1.31 ~ +2.00). 95% 범위까지 0 이하인 것은 43개
#   48시간: 65개 모두 기준을 지킴(거리 −3.11 ~ −0.57). 95% 범위 위 끝까지 모두 0 이하
#   V4_검증값_대조.py B의 값과 같음(예: 쌍 24시간 +0.4153 ± 0.1242, 알림 엄격 24시간 −0.2055, 12월 쌍 +0.11 0에 걸침)
# 결정_신호별: 높음 10,888(16.44%) / 중간 82,833(9.63%) / 낮음 212,513(4.41%), 신호 있음 9,770/93,721 = 10.42%,
#   2.3648배 (sql/16 16-7과 같음)
# 근거_발송량: 48시간 533,792 → 437,170 → 435,772 (18.10% → 18.36%, sql/18·sql/20 20-3과 같음)
#   24시간 574,998 → 477,400 → 476,225 (16.97% → 17.18%)
#   → 알림 감소의 대부분(48시간 18.36%p 중 18.10%p)은 손님이 뺀 상품을 빼는 데서 나온다
# 품질_0원알림: 0원 상품만 든 48시간 알림 702 / 435,772 = 0.16%, 2월 491 / 65,037 = 0.75% (sql/21 21-2와 같음)
# 품질_신호등: 원본 줄 수 − 1 = 적재 행 수가 5개월 모두 같음. 2020-02 가격 0 이하 1.72%만 경고, 나머지 29칸 통과
#   (정의서 4-1·4-2의 관측 범위와 같음)

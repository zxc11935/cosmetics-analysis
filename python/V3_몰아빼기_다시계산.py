# =====================================================================
# 검증 V4 확장: 몰아서 빼기 묶음(M5, sql/05 5-2)과 V3-5·V3-6(sql/28)을 원본 CSV에서 다시 계산해 SQL과 대조
# 왜: 몰아서 빼기 표시는 V3-6의 알림 감소 범위(결론 ②)를 정한다. SQL을 거치지 않고 같은 정의로 다시 계산한다.
#     묶는 방법(sql/05·28과 같음): (손님, 상품, 시각)이 같은 줄은 먼저 하나로 합치고, 손님마다 빼기를
#     (시각, 상품 번호) 순서로 놓고 바로 앞 빼기와 간격이 기준 이하면 같은 묶음으로 잇는다.
#     간격과 묶음 번호를 같은 순서로 재야 같은 초에 여러 줄을 뺀 경우에도 묶음이 하나로 정해진다(sql/16 16-1의 메모와 같은 원리).
# 확인: sql/05 5-2, sql/28의 결과와 같아야 한다.
# 실행: 프로젝트 폴더에서 python python/V3_몰아빼기_다시계산.py  (duckdb 필요, 원본 CSV는 data/raw)
# 결과: 맨 아래 "결과 기록"에 적는다
# =====================================================================
import sys, time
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
    f"event_type, product_id, category_id, user_id, user_session "
    f"FROM read_csv('{RAW}/{f}.csv', header = true, columns = {COLS})" for f in FILES))
con.execute("CREATE TABLE buys AS SELECT user_id, product_id, category_id, event_time FROM ev WHERE event_type = 'purchase'")
con.execute("CREATE TABLE rems AS SELECT user_id, product_id, event_time, rowid AS rid FROM ev WHERE event_type = 'remove_from_cart'")
con.execute("CREATE TABLE carts AS SELECT user_id, event_time, user_session, rowid AS rid FROM ev WHERE event_type = 'cart'")
con.execute("CREATE TABLE sess AS SELECT user_id, user_session, MIN(event_time) AS s0 FROM ev "
            "WHERE user_session IS NOT NULL GROUP BY 1, 2")
con.execute("""
CREATE TABLE pairs AS
SELECT user_id, product_id, MIN(event_time) AS cart_time, MIN(category_id) AS cat_min,
       arg_min_null(category_id, (event_time, rowid)) AS cat_first
FROM ev WHERE event_type = 'cart' GROUP BY 1, 2
""")
con.execute("DROP TABLE ev")
# 빼기 기록에서 (손님, 상품, 시각)이 같은 줄을 하나로
con.execute("CREATE TABLE rd AS SELECT DISTINCT user_id, product_id, event_time FROM rems")

def groups(src, order):
    """간격(LAG)과 묶음 번호(누적 합)를 같은 순서로 잰다. 간격이 0·2·5초보다 크면 새 묶음"""
    return f"""
    WITH g AS (SELECT *,
                      epoch(event_time) - epoch(lag(event_time) OVER (PARTITION BY user_id ORDER BY {order})) AS gap
               FROM {src}),
    b AS (SELECT user_id, product_id, event_time,
                 SUM(CASE WHEN gap IS NULL OR gap > 0 THEN 1 ELSE 0 END) OVER w AS g0,
                 SUM(CASE WHEN gap IS NULL OR gap > 2 THEN 1 ELSE 0 END) OVER w AS g2,
                 SUM(CASE WHEN gap IS NULL OR gap > 5 THEN 1 ELSE 0 END) OVER w AS g5
          FROM g WINDOW w AS (PARTITION BY user_id ORDER BY {order} ROWS UNBOUNDED PRECEDING))"""

def m5(src, order):
    return con.execute(groups(src, order) + """,
    sizes AS (SELECT '0초' r, COUNT(DISTINCT product_id) n FROM b GROUP BY user_id, g0
              UNION ALL SELECT '2초', COUNT(DISTINCT product_id) FROM b GROUP BY user_id, g2
              UNION ALL SELECT '5초', COUNT(DISTINCT product_id) FROM b GROUP BY user_id, g5)
    SELECT r, COUNT(*), SUM(n), 100.0 * SUM(n) FILTER (WHERE n >= 2) / SUM(n), 100.0 * SUM(n) FILTER (WHERE n >= 11) / SUM(n)
    FROM sizes GROUP BY r ORDER BY r""").fetchall()

print("## M5 (sql/05 5-2): 기준 빼기동작 빠진상품 2개이상% 11개이상%")
for r in m5("rd", "event_time, product_id"):
    print(f"{r[0]}  {r[1]:,}  {r[2]:,}  {r[3]:.4f}  {r[4]:.4f}")
print("  확인 1: 0초 기준 동작 수 = 손님별로 서로 다른 초의 수 →", f"{con.execute('SELECT COUNT(*) FROM (SELECT DISTINCT user_id, event_time FROM rd)').fetchone()[0]:,}")
print("  확인 2: 합치기 전 줄에 원본 줄 순서까지 넣어 순서를 하나로 정해도 같은가")
for r in m5("rems", "event_time, product_id, rid"):
    print(f"  {r[0]}  {r[1]:,}  {r[2]:,}  {r[3]:.4f}  {r[4]:.4f}")

# 28-0: 빼기 줄(손님, 상품, 시각)마다 몰아서 빼기 표시
con.execute("CREATE TABLE bursts AS " + groups("rd", "event_time, product_id") + """,
    s0 AS (SELECT user_id, g0, COUNT(DISTINCT product_id) >= 2 AS multi FROM b GROUP BY 1, 2),
    s2 AS (SELECT user_id, g2, COUNT(DISTINCT product_id) >= 2 AS multi FROM b GROUP BY 1, 2),
    s5 AS (SELECT user_id, g5, COUNT(DISTINCT product_id) >= 2 AS multi FROM b GROUP BY 1, 2)
    SELECT b.user_id, b.product_id, b.event_time, s0.multi AS bulk0, s2.multi AS bulk2, s5.multi AS bulk5
    FROM b JOIN s0 USING (user_id, g0) JOIN s2 USING (user_id, g2) JOIN s5 USING (user_id, g5)""")
r = con.execute("SELECT COUNT(*), 100.0 * AVG(bulk0::INT), 100.0 * AVG(bulk2::INT), 100.0 * AVG(bulk5::INT) FROM bursts").fetchone()
print(f"\n## 28-0b 빼기 줄 {r[0]:,}, 몰아서 빼기 {r[1]:.4f}% / {r[2]:.4f}% / {r[3]:.4f}%")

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
    SELECT p.user_id, p.product_id, p.cart_time, s.t AS fs, c.t AS fsim, r.t AS fr,
           coalesce(bu.bulk0, false) AS k0, coalesce(bu.bulk2, false) AS k2, coalesce(bu.bulk5, false) AS k5
    FROM pairs p LEFT JOIN s USING (user_id, product_id) LEFT JOIN c USING (user_id, product_id)
                 LEFT JOIN r USING (user_id, product_id)
                 LEFT JOIN bursts bu ON bu.user_id = p.user_id AND bu.product_id = p.product_id AND bu.event_time = r.t
    """)

first_times("ct", "cat_min", 10)     # cart_times
first_times("pt", "cat_first", 30)   # pair_times

# 정의 다섯 개의 대기·낭비 (sql/28과 같은 식)
def cond(s):
    pend = lambda fr: f"(least(fs, fsim, {fr}) IS NULL OR least(fs, fsim, {fr}) >= {s})"
    return {
        "p_base": pend("fr"),
        "p_b0": pend("CASE WHEN k0 THEN NULL ELSE fr END"),
        "p_b2": pend("CASE WHEN k2 THEN NULL ELSE fr END"),
        "p_b5": pend("CASE WHEN k5 THEN NULL ELSE fr END"),
        "w_base": f"coalesce(least(fs, fsim) < {s} + INTERVAL 7 DAY, false)",
        "w_prio": f"(coalesce(fs < {s} + INTERVAL 7 DAY, false) OR (coalesce(fsim < {s} + INTERVAL 7 DAY, false) "
                  f"AND (fr IS NULL OR fr >= {s} + INTERVAL 7 DAY)))",
    }
DEFS = [("기본", "p_base", "w_base"), ("분류순서", "p_base", "w_prio"), ("몰아0초", "p_b0", "w_base"),
        ("몰아2초", "p_b2", "w_base"), ("몰아5초", "p_b5", "w_base")]

print("\n## 28-1 쌍 낭비율: T 기본 분류순서 몰아0초 몰아2초 몰아5초 대기쌍증가(2초)")
c = cond("(cart_time + to_hours(t.h))")
sel = ", ".join(f"100.0 * COUNT(*) FILTER (WHERE {c[p]} AND {c[w]}) / COUNT(*) FILTER (WHERE {c[p]})" for _, p, w in DEFS)
rows = con.execute(f"""SELECT t.h, {sel}, 100.0 * COUNT(*) FILTER (WHERE {c['p_b2']}) / COUNT(*) FILTER (WHERE {c['p_base']}) - 100
    FROM ct CROSS JOIN (SELECT unnest([1, 3, 4, 6, 10, 12, 24, 48, 72]) AS h) t
    WHERE cart_time < TIMESTAMP '2020-02-20' GROUP BY t.h ORDER BY t.h""").fetchall()
pair_rates = {}
for r in rows:
    print("  ".join([str(r[0])] + [f"{v:.4f}" for v in r[1:]]))
    pair_rates[r[0]] = r[1:6]

# 알림 단위: 구간(같은 초는 원본 줄 순서), 정의마다 남은 상품 n과 알아서 산 상품 b
con.execute("""CREATE TABLE ep5 (h INT, user_id BIGINT, ep BIGINT, ep_start TIMESTAMP, ep_end TIMESTAMP, send_time TIMESTAMP,
    last_session VARCHAR, n_simple BIGINT, n_base BIGINT, b_base BIGINT, b_prio BIGINT, n_b0 BIGINT, b_b0 BIGINT,
    n_b2 BIGINT, b_b2 BIGINT, n_b5 BIGINT, b_b5 BIGINT)""")
c = cond("e.send_time")
for h in [1, 4, 12, 24, 48]:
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
    INSERT INTO ep5
    SELECT {h}, e.user_id, e.ep, e.ep_start, e.ep_end, e.send_time, e.last_session,
           COUNT(*) FILTER (WHERE fs IS NULL OR fs >= e.send_time),
           COUNT(*) FILTER (WHERE {c['p_base']}), COUNT(*) FILTER (WHERE {c['p_base']} AND {c['w_base']}),
           COUNT(*) FILTER (WHERE {c['p_base']} AND {c['w_prio']}),
           COUNT(*) FILTER (WHERE {c['p_b0']}), COUNT(*) FILTER (WHERE {c['p_b0']} AND {c['w_base']}),
           COUNT(*) FILTER (WHERE {c['p_b2']}), COUNT(*) FILTER (WHERE {c['p_b2']} AND {c['w_base']}),
           COUNT(*) FILTER (WHERE {c['p_b5']}), COUNT(*) FILTER (WHERE {c['p_b5']} AND {c['w_base']})
    FROM eps e JOIN pt p ON p.user_id = e.user_id AND p.cart_time >= e.ep_start AND p.cart_time <= e.ep_end
    WHERE e.send_time < TIMESTAMP '2020-02-23'
    GROUP BY 1, 2, 3, 4, 5, 6, 7""")

NB = [("기본", "n_base", "b_base"), ("분류순서", "n_base", "b_prio"), ("몰아0초", "n_b0", "b_b0"),
      ("몰아2초", "n_b2", "b_b2"), ("몰아5초", "n_b5", "b_b5")]
print("\n## 28-2 알림: 정의 T 알림수 엄격 느슨 중간값")
alert_rates = {}
for name, n, b in NB:
    for r in con.execute(f"""SELECT h, COUNT(*), 100.0 * AVG(({b} > 0)::INT), 100.0 * AVG(({b} = {n})::INT), 100.0 * AVG({b}::DOUBLE / {n})
                             FROM ep5 WHERE {n} > 0 GROUP BY h ORDER BY h""").fetchall():
        print(f"{name}  {r[0]}  {r[1]:,}  {r[2]:.4f}  {r[3]:.4f}  {r[4]:.4f}")
        alert_rates[(name, r[0])] = r[2:]

print("\n## 고른 T(절반 규칙: 1시간 값의 절반 이하가 되는 가장 이른 T)")
for i, (name, _, _) in enumerate(DEFS):
    half = pair_rates[1][i] / 2
    tp = next((h for h in [1, 3, 4, 6, 10, 12, 24, 48, 72] if pair_rates[h][i] <= half), None)
    ta = []
    for j in range(3):
        half_a = alert_rates[(name, 1)][j] / 2
        ta.append(next((h for h in [1, 4, 12, 24, 48] if alert_rates[(name, h)][j] <= half_a), None))
    print(f"{name}: 쌍 {tp} (기준선 {half:.4f}, 24시간 {pair_rates[24][i]:.4f}) / 알림 엄격·느슨·중간값 {ta}")

# 28-3: 48시간 알림 감소와 신호 있음 ÷ 없음(엄격, 11월 이후)
con.execute("""
CREATE TABLE sig AS
SELECT e.*, CASE WHEN e.ep_start < TIMESTAMP '2019-11-01' THEN NULL
       WHEN EXISTS (SELECT 1 FROM sess x WHERE x.user_id = e.user_id AND x.s0 > e.ep_end AND x.s0 < e.send_time
                      AND x.user_session <> e.last_session)
         OR EXISTS (SELECT 1 FROM buys x WHERE x.user_id = e.user_id
                      AND x.event_time >= e.ep_start - INTERVAL 30 DAY AND x.event_time < e.ep_start) THEN true
       ELSE false END AS signal
FROM ep5 e WHERE e.h = 48""")
print("\n## 28-3 48시간: 정의 단순 우리 감소% 신호있음 그중삼 신호없음 그중삼 배수")
simple = con.execute("SELECT COUNT(*) FROM sig WHERE n_simple > 0").fetchone()[0]
for name, n, b in NB:
    r = con.execute(f"""SELECT COUNT(*) FILTER (WHERE {n} > 0),
        COUNT(*) FILTER (WHERE {n} > 0 AND signal), COUNT(*) FILTER (WHERE {n} > 0 AND signal AND {b} > 0),
        COUNT(*) FILTER (WHERE {n} > 0 AND NOT signal), COUNT(*) FILTER (WHERE {n} > 0 AND NOT signal AND {b} > 0) FROM sig""").fetchone()
    ratio = (r[2] / r[1]) / (r[4] / r[3])
    print(f"{name}  {simple:,}  {r[0]:,}  {100 * (1 - r[0] / simple):.4f}  {r[1]:,}  {r[2]:,}  {r[3]:,}  {r[4]:,}  {ratio:.4f}")
print(f"\n끝 ({time.time() - t0:.0f}초)")

# ---------------------------------------------------------------------
# 결과 기록
# ---------------------------------------------------------------------
# 실행: 2026-11-10, 약 45초
#   M5: 0초 2,820,853 / 2,985,673 / 10.0% / 0.5%, 2초 1,907,569 / 2,715,666 / 42.0% / 8.8%, 5초 1,593,823 / 2,695,627 / 56.0% / 13.3%
#       반복 빼기 2,985,673 − 2,715,666 = 270,007
#       확인 1: 0초 동작 수 2,820,853 = 손님별로 서로 다른 초의 수. 확인 2: 원본 줄 순서까지 넣어 순서를 정해도 같다
#   28-0b: 2,985,673줄, 몰아서 빼기 10.0% / 42.5% / 56.2%
#   28-1: 몰아0초 1시간 18.77%, 대기 쌍 증가(2초) 1·24·48·72시간 8.8 / 14.3 / 16.8 / 18.7%
#   28-2(48시간): 몰아0초 442,499통 5.54 / 3.12 / 4.60%, 몰아2초 459,499통 5.46 / 2.86 / 4.40%, 몰아5초 466,408통 5.42 / 2.75 / 4.32%
#   고른 T: 다섯 정의 모두 쌍 48시간, 알림 엄격·느슨·중간값 24시간 (분류순서 24시간 6.95% vs 기준선 6.90%)
#   28-3: 감소 18.4 / 18.4 / 17.1 / 13.9 / 12.6%, 배수 2.36 / 2.33 / 2.34 / 2.28 / 2.26
#   → sql/05 5-2, sql/28의 결과와 모두 같다

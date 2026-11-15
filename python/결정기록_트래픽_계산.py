# =====================================================================
# 결정 기록 5·6번의 A/B 트래픽 비교를 계산으로 남김
# 왜: 결정 기록 5번(가격을 그룹 기준에서 뺌)과 6번(3등급 → 혼합안)은 "그룹마다 효과를 따로 재려면
#     필요한 트래픽(상대값)"을 근거로 썼다. 이 값을 정해진 방법으로 계산해 파일로 남긴다.
# 방법: 그룹마다 효과를 따로 재면, 모으기 가장 어려운 그룹이 실험 기간을 정한다.
#       필요한 트래픽 ∝ 그룹들 가운데 가장 큰 (그 그룹에 필요한 수 ÷ 그 그룹의 비중).
#       그룹에 필요한 수는 AB_설계_계산.py와 같은 두 비율 비교 공식(상대 효과 10%, '덜 정밀하게'는 20%).
#       대조군 비율 = 그 그룹에서 알림 없이 산 비율(쌍 단위: 낭비율, 알림 단위: 엄격 기준 알아서 산 비율).
#       유의수준·검정력은 모든 안에 똑같이 곱해져 상대값에서는 지워진다.
# 대상: 쌍 단위 = 2019-11-01 이후 담은 48시간 대기 쌍(sql/10 10-2, sql/14와 같음)
#       알림 단위 = 11월 이후 시작한 48시간 알림(결론 ④와 같음)
# 실행: 프로젝트 폴더에서 python python/결정기록_트래픽_계산.py  (duckdb, scipy 필요, 원본 CSV는 data/raw)
# 결과: 맨 아래 "결과 기록"
# =====================================================================
import sys, time
import duckdb
from scipy.stats import norm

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
    f"event_type, product_id, category_id, price, user_id, user_session "
    f"FROM read_csv('{RAW}/{f}.csv', header = true, columns = {COLS})" for f in FILES))
con.execute("CREATE TABLE buys AS SELECT user_id, product_id, category_id, event_time FROM ev WHERE event_type = 'purchase'")
con.execute("CREATE TABLE rems AS SELECT user_id, product_id, event_time FROM ev WHERE event_type = 'remove_from_cart'")
con.execute("CREATE TABLE views AS SELECT user_id, product_id, user_session, event_time FROM ev WHERE event_type = 'view'")
con.execute("CREATE TABLE carts AS SELECT user_id, event_time, user_session, rowid AS rid FROM ev WHERE event_type = 'cart'")
con.execute("CREATE TABLE sess AS SELECT user_id, user_session, MIN(event_time) AS s0 FROM ev "
            "WHERE user_session IS NOT NULL GROUP BY 1, 2")
con.execute("""CREATE TABLE pairs AS
SELECT user_id, product_id, MIN(event_time) AS cart_time, MIN(category_id) AS cat_min,
       arg_min_null(category_id, (event_time, rowid)) AS cat_first,
       arg_min_null(user_session, (event_time, rowid)) AS cart_session,
       arg_min_null(price, (event_time, rowid)) AS cart_price
FROM ev WHERE event_type = 'cart' GROUP BY 1, 2""")
con.execute("DROP TABLE ev")

def first_times(name, cat, days, where=""):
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
    SELECT p.*, s.t AS fs, c.t AS fsim, r.t AS fr
    FROM pairs p LEFT JOIN s USING (user_id, product_id) LEFT JOIN c USING (user_id, product_id)
                 LEFT JOIN r USING (user_id, product_id) {where}""")

first_times("ct", "cat_min", 10, "WHERE p.cart_time < TIMESTAMP '2020-02-20'")   # cart_times
first_times("pt", "cat_first", 30)                                                # pair_times

# 쌍 단위: 11월 이후 48시간 대기 쌍과 두 신호(sql/09·10, sql/14)
con.execute("""CREATE TABLE pp AS
WITH p AS (SELECT *, cart_time + INTERVAL 48 HOUR AS st,
                  coalesce(least(fs, fsim) < cart_time + INTERVAL 48 HOUR + INTERVAL 7 DAY, false) AS w
           FROM ct WHERE cart_time >= TIMESTAMP '2019-11-01' AND cart_session IS NOT NULL
             AND (least(fs, fsim, fr) IS NULL OR least(fs, fsim, fr) >= cart_time + INTERVAL 48 HOUR))
SELECT p.w, p.cart_price,
  EXISTS (SELECT 1 FROM views v WHERE v.user_id = p.user_id AND v.product_id = p.product_id
            AND v.event_time > p.cart_time AND v.event_time < p.st AND v.user_session <> p.cart_session)
  OR EXISTS (SELECT 1 FROM sess s WHERE s.user_id = p.user_id AND s.s0 > p.cart_time AND s.s0 < p.st
            AND s.user_session <> p.cart_session) AS cb,
  EXISTS (SELECT 1 FROM buys b WHERE b.user_id = p.user_id AND b.event_time >= p.cart_time - INTERVAL 30 DAY
            AND b.event_time < p.cart_time) AS bb
FROM p""")

# 알림 단위: 48시간 구간, 11월 이후 시작, 두 신호(결론 ④와 같은 정의)
con.execute("""CREATE TABLE eps AS
WITH c AS (SELECT user_id, event_time, user_session, rid,
                  event_time - lag(event_time) OVER (PARTITION BY user_id ORDER BY event_time, rid) AS gap FROM carts),
     e AS (SELECT *, SUM(CASE WHEN gap IS NULL OR gap >= INTERVAL 48 HOUR THEN 1 ELSE 0 END)
                       OVER (PARTITION BY user_id ORDER BY event_time, rid ROWS UNBOUNDED PRECEDING) AS ep FROM c)
SELECT user_id, ep, MIN(event_time) AS ep_start, MAX(event_time) AS ep_end, MAX(event_time) + INTERVAL 48 HOUR AS send_time,
       arg_max_null(user_session, (event_time, rid)) AS last_session
FROM e GROUP BY 1, 2""")
con.execute("""CREATE TABLE aa AS
WITH a AS (SELECT e.user_id, e.ep, e.ep_start, e.ep_end, e.send_time, e.last_session,
    COUNT(*) FILTER (WHERE least(p.fs, p.fsim, p.fr) IS NULL OR least(p.fs, p.fsim, p.fr) >= e.send_time) AS k,
    COUNT(*) FILTER (WHERE (least(p.fs, p.fsim, p.fr) IS NULL OR least(p.fs, p.fsim, p.fr) >= e.send_time)
                       AND least(p.fs, p.fsim) < e.send_time + INTERVAL 7 DAY) AS b
  FROM eps e JOIN pt p ON p.user_id = e.user_id AND p.cart_time >= e.ep_start AND p.cart_time <= e.ep_end
  WHERE e.send_time < TIMESTAMP '2020-02-23' AND e.ep_start >= TIMESTAMP '2019-11-01' GROUP BY 1, 2, 3, 4, 5, 6)
SELECT a.k, a.b > 0 AS w,
  EXISTS (SELECT 1 FROM sess x WHERE x.user_id = a.user_id AND x.s0 > a.ep_end AND x.s0 < a.send_time
            AND x.user_session <> a.last_session) AS cb,
  EXISTS (SELECT 1 FROM buys x WHERE x.user_id = a.user_id AND x.event_time >= a.ep_start - INTERVAL 30 DAY
            AND x.event_time < a.ep_start) AS bb
FROM a WHERE a.k > 0""")
print(f"준비 ({time.time() - t0:.0f}초)", flush=True)

# ---------------------------------------------------------------------
za, zb = norm.ppf(1 - 0.05 / 2), norm.ppf(0.8)    # 상대값에서는 지워진다
def n_needed(p, rel):
    p2 = p * (1 + rel)
    return (za + zb) ** 2 * (p * (1 - p) + p2 * (1 - p2)) / (p2 - p) ** 2

def groups(tbl, key, extra=""):
    rows = con.execute(f"""SELECT {key} AS g, COUNT(*)::DOUBLE / SUM(COUNT(*)) OVER () AS s, AVG(w::INT) AS p, COUNT(*) AS n
                           FROM {tbl} {extra} GROUP BY 1 ORDER BY 1""").fetchall()
    return rows

def traffic(rows, rel=lambda g: 0.10):
    v = [(n_needed(p, rel(g)) / s, g) for g, s, p, n in rows]
    for g, s, p, n in rows:
        print(f"    {g}: 비중 {100 * s:.2f}%, 알림 없이 산 비율 {100 * p:.2f}% ({n:,}), 필요한 수 ÷ 비중 {n_needed(p, rel(g)) / s:,.0f}")
    m = max(v)
    print(f"    → 기간을 정하는 그룹: {m[1]}")
    return m[0]

TIER = "CASE WHEN cb AND bb THEN '1_높음' WHEN cb OR bb THEN '2_중간' ELSE '3_낮음' END"
print("\n## 쌍 단위 (결정 기록 5번, 3등급 = 1)")
print("  3등급"); t3 = traffic(groups("pp", TIER))
print("  가격 없이 4칸(H6 × H7)"); t4 = traffic(groups("pp", "(CASE WHEN cb THEN '돌아옴' ELSE '안 돌아옴' END) || '·' || (CASE WHEN bb THEN '최근 구매' ELSE '없음' END)"))
print("  3등급 × 싼(1.73 이하) / 나머지 6그룹"); t6 = traffic(groups("pp", TIER + " || CASE WHEN cart_price <= 1.73 THEN '·싼' ELSE '·나머지' END", "WHERE cart_price > 0"))
print(f"  4칸 ÷ 3등급 = {t4 / t3:.2f}배, 6그룹 ÷ 3등급 = {t6 / t3:.2f}배")

print("\n## 알림 단위 (결정 기록 6번, 2등급 = 1)")
print("  2등급(신호 있음 / 없음)"); a2 = traffic(groups("aa", "CASE WHEN cb OR bb THEN '1_신호 있음' ELSE '2_신호 없음' END"))
print("  3등급"); a3 = traffic(groups("aa", TIER))
print("  3등급 + 높음만 상대 20%"); a3b = traffic(groups("aa", TIER), rel=lambda g: 0.20 if g == '1_높음' else 0.10)
r = con.execute(f"""SELECT AVG(w::INT) FILTER (WHERE {TIER} = '1_높음') / AVG(w::INT) FILTER (WHERE {TIER} = '2_중간'),
                           AVG(w::INT) FILTER (WHERE cb OR bb) / AVG(w::INT) FILTER (WHERE NOT (cb OR bb)),
                           AVG(k) FILTER (WHERE {TIER} = '1_높음') FROM aa""").fetchone()
print(f"  3등급 ÷ 2등급 = {a3 / a2:.2f}배, (3등급 + 높음 20%) ÷ 2등급 = {a3b / a2:.2f}배")
print(f"  높음 ÷ 중간 = {r[0]:.2f}배, 신호 있음 ÷ 없음 = {r[1]:.2f}배, 높음 알림의 평균 상품 수 {r[2]:.2f}개")
print(f"\n끝 ({time.time() - t0:.0f}초)")

# ---------------------------------------------------------------------
# 결과 기록
# ---------------------------------------------------------------------
# 실행: 2026-11-11, 약 30초
#   쌍 단위(3등급 = 1): 가격 없이 4칸 1.62배(기간을 정하는 그룹: 안 돌아옴·최근 구매), '싼 / 나머지' 6그룹 2.91배(높음·싼)
#   알림 단위(2등급 = 1): 3등급 4.54배(높음, 알림의 3.56%), 3등급 + 높음만 상대 20% 1.18배
#   함께 나온 값: 높음 ÷ 중간 1.71배, 신호 있음 ÷ 없음 2.36배, 높음 알림의 평균 상품 수 5.53개(정의서와 같음)
#   대상 수는 sql/10 10-2, sql/14 14-1, 결론 ④(93,721 / 212,513통)와 같다

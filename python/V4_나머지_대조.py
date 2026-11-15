# =====================================================================
# 검증 V4 확장: 탐색·분석·점검 단계의 나머지 표를 원본 CSV에서 다시 계산해 SQL과 대조
# 왜: 결론 ①~⑤와 검증 표는 V4_파이썬_대조.py, V4_추가_대조.py, V4_검증값_대조.py,
#     V3_몰아빼기_다시계산.py, V8_최소간격_대조.py로 대조했다. 정의서에 실리는 나머지 숫자
#     (M1 ~ M6, B1, H6 ~ H12, 3등급, 점검 쿼리 19 ~ 21, V5)도 SQL을 거치지 않고 같은 정의로 다시 계산한다.
#     표는 각 sql 파일의 결과 주석과 같은 순서로 찍는다(비율은 반올림 전, 소수 넷째 자리).
# 실행: 프로젝트 폴더에서 python python/V4_나머지_대조.py  (duckdb 필요, 원본 CSV는 data/raw)
#       (인자 1 = 원본 CSV 폴더, 인자 2 = 임시 폴더)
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
    f"SELECT '{f}' AS source_file, strptime(replace(event_time, ' UTC', ''), '%Y-%m-%d %H:%M:%S') AS event_time, "
    f"event_type, product_id, category_id, category_code, price, user_id, user_session "
    f"FROM read_csv('{RAW}/{f}.csv', header = true, columns = {COLS})" for f in FILES))
con.execute("CREATE TABLE buys AS SELECT user_id, product_id, category_id, event_time, price FROM ev WHERE event_type = 'purchase'")
con.execute("CREATE TABLE rems AS SELECT user_id, product_id, event_time FROM ev WHERE event_type = 'remove_from_cart'")
con.execute("CREATE TABLE views AS SELECT user_id, product_id, user_session, event_time FROM ev WHERE event_type = 'view'")
con.execute("CREATE TABLE carts AS SELECT user_id, product_id, event_time FROM ev WHERE event_type = 'cart'")
con.execute("CREATE TABLE sess AS SELECT user_id, user_session, MIN(event_time) AS s0 FROM ev "
            "WHERE user_session IS NOT NULL GROUP BY 1, 2")
con.execute("""CREATE TABLE pairs AS
SELECT user_id, product_id, MIN(event_time) AS cart_time, MIN(category_id) AS cat_min,
       arg_min_null(category_id, (event_time, rowid)) AS cat_first,
       arg_min_null(user_session, (event_time, rowid)) AS cart_session,
       arg_min_null(price, (event_time, rowid)) AS cart_price
FROM ev WHERE event_type = 'cart' GROUP BY 1, 2""")
print(f"재료 준비 ({time.time() - t0:.0f}초)", flush=True)

def q(title, sql):
    print(f"\n## {title}")
    for r in con.execute(sql).fetchall():
        print("  ".join("-" if v is None else (f"{v:,}" if isinstance(v, int) else (f"{v:.4f}" if isinstance(v, float) else str(v))) for v in r))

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
first_times("o7", "cat_min", 7, "WHERE p.cart_time < TIMESTAMP '2020-02-23'")    # cart_outcomes(7일)
first_times("pt", "cat_first", 30)                                                # pair_times

# ---------------------------------------------------------------------
# sql/04: M2 ~ M4
# ---------------------------------------------------------------------
con.execute("""CREATE TABLE oc AS SELECT *,
  CASE WHEN fs IS NOT NULL THEN '1_같은 상품 구매' WHEN fsim IS NOT NULL THEN '2_같은 카테고리 다른 상품 구매'
       WHEN fr IS NOT NULL THEN '3_뺐음' ELSE '4_그대로 남음' END AS outcome FROM o7""")
q("4-3 결과별 쌍", "SELECT outcome, COUNT(*), 100.0 * COUNT(*) / SUM(COUNT(*)) OVER () FROM oc GROUP BY 1 ORDER BY 1")
q("4-4 결과 다른상품구매 쌍 나중구매 비율", """
WITH b AS (SELECT o.outcome,
    EXISTS (SELECT 1 FROM buys p WHERE p.user_id = o.user_id AND p.product_id <> o.product_id
              AND p.event_time >= o.cart_time AND p.event_time < o.cart_time + INTERVAL 7 DAY) AS other7,
    EXISTS (SELECT 1 FROM buys p WHERE p.user_id = o.user_id AND p.product_id = o.product_id
              AND p.event_time >= o.cart_time + INTERVAL 7 DAY AND p.event_time < o.cart_time + INTERVAL 30 DAY) AS later
  FROM oc o WHERE o.outcome IN ('3_뺐음', '4_그대로 남음') AND o.cart_time < TIMESTAMP '2020-01-31')
SELECT outcome, other7, COUNT(*), COUNT(*) FILTER (WHERE later), 100.0 * COUNT(*) FILTER (WHERE later) / COUNT(*)
FROM b GROUP BY 1, 2 ORDER BY 1, 2""")

# ---------------------------------------------------------------------
# sql/05 5-1: M6 (뺀 순간과 가장 가까운 구매)
# ---------------------------------------------------------------------
q("5-1 M6", """
WITH r AS (SELECT user_id, product_id, fr AS rt FROM oc WHERE outcome = '3_뺐음'),
g AS (SELECT r.user_id, r.product_id,
        MIN(abs(epoch(p.event_time) - epoch(r.rt))) AS gap
      FROM r LEFT JOIN buys p ON p.user_id = r.user_id
        AND p.event_time BETWEEN r.rt - INTERVAL 1 DAY AND r.rt + INTERVAL 1 DAY
      GROUP BY 1, 2)
SELECT CASE WHEN gap IS NULL THEN '5_없음' WHEN gap <= 5 THEN '1_5초' WHEN gap <= 60 THEN '2_1분'
            WHEN gap <= 3600 THEN '3_1시간' ELSE '4_하루' END, COUNT(*), 100.0 * COUNT(*) / SUM(COUNT(*)) OVER ()
FROM g GROUP BY 1 ORDER BY 1""")

# ---------------------------------------------------------------------
# sql/06: B1
# ---------------------------------------------------------------------
q("06 B1 방문 담은손님 산손님 담은비율 산비율", """
SELECT source_file, COUNT(DISTINCT user_id), COUNT(DISTINCT user_id) FILTER (WHERE event_type = 'cart'),
       COUNT(DISTINCT user_id) FILTER (WHERE event_type = 'purchase'),
       100.0 * COUNT(DISTINCT user_id) FILTER (WHERE event_type = 'cart') / COUNT(DISTINCT user_id),
       100.0 * COUNT(DISTINCT user_id) FILTER (WHERE event_type = 'purchase') / COUNT(DISTINCT user_id)
FROM ev GROUP BY 1 ORDER BY MIN(event_time)""")

# ---------------------------------------------------------------------
# 48시간 대기 쌍(D1)과 H6 표시 (sql/09 9-2)
# ---------------------------------------------------------------------
con.execute("""CREATE TABLE pend48 AS
SELECT *, cart_time + INTERVAL 48 HOUR AS send_time,
       coalesce(least(fs, fsim) < cart_time + INTERVAL 48 HOUR + INTERVAL 7 DAY, false) AS wasted,
       strftime(cart_time, '%Y-%m') AS m
FROM ct WHERE least(fs, fsim, fr) IS NULL OR least(fs, fsim, fr) >= cart_time + INTERVAL 48 HOUR""")
con.execute("""CREATE TABLE h6 AS
SELECT p.*,
  EXISTS (SELECT 1 FROM views v WHERE v.user_id = p.user_id AND v.product_id = p.product_id
            AND v.event_time > p.cart_time AND v.event_time < p.send_time AND v.user_session <> p.cart_session) AS reviewed,
  EXISTS (SELECT 1 FROM sess s WHERE s.user_id = p.user_id AND s.s0 > p.cart_time AND s.s0 < p.send_time
            AND s.user_session <> p.cart_session) AS returned,
  EXISTS (SELECT 1 FROM views v WHERE v.user_id = p.user_id AND v.product_id = p.product_id
            AND v.event_time >= p.cart_time + INTERVAL 1 HOUR AND v.event_time < p.send_time) AS reviewed_1h,
  EXISTS (SELECT 1 FROM sess s WHERE s.user_id = p.user_id AND s.s0 >= p.cart_time + INTERVAL 1 HOUR
            AND s.s0 < p.send_time) AS returned_1h,
  EXISTS (SELECT 1 FROM buys b WHERE b.user_id = p.user_id AND b.event_time >= p.cart_time - INTERVAL 30 DAY
            AND b.event_time < p.cart_time) AS bought_before
FROM pend48 p WHERE p.cart_session IS NOT NULL""")
q("9-2 h6 쌍 수", "SELECT COUNT(*) FROM h6")
q("9-3 정의 그룹 쌍 비중 낭비 낭비율", """
SELECT d, g, COUNT(*), 100.0 * COUNT(*) / SUM(COUNT(*)) OVER (PARTITION BY d), COUNT(*) FILTER (WHERE wasted),
       100.0 * AVG(wasted::INT) FROM (
  SELECT '1주' d, CASE WHEN reviewed THEN 'A' WHEN returned THEN 'B' ELSE 'C' END g, wasted FROM h6
  UNION ALL SELECT '2확인', CASE WHEN reviewed_1h THEN 'A' WHEN returned_1h THEN 'B' ELSE 'C' END, wasted FROM h6)
GROUP BY 1, 2 ORDER BY 1, 2""")
q("9-4 정의 달 돌아옴비중 돌아옴낭비율 안돌아옴낭비율 배수", """
SELECT d, m, 100.0 * AVG(cb::INT), 100.0 * AVG(wasted::INT) FILTER (WHERE cb), 100.0 * AVG(wasted::INT) FILTER (WHERE NOT cb),
       AVG(wasted::INT) FILTER (WHERE cb) / AVG(wasted::INT) FILTER (WHERE NOT cb) FROM (
  SELECT '1주' d, m, reviewed OR returned cb, wasted FROM h6
  UNION ALL SELECT '2확인', m, reviewed_1h OR returned_1h, wasted FROM h6)
GROUP BY 1, 2 ORDER BY 1, 2""")

# ---------------------------------------------------------------------
# sql/10: H7, sql/14: 3등급, sql/13 13-2·13-3: H10
# ---------------------------------------------------------------------
q("10-1 달 대기쌍 최근구매비중 있음낭비율 없음낭비율 배수", """
WITH x AS (SELECT p.m, p.wasted, EXISTS (SELECT 1 FROM buys b WHERE b.user_id = p.user_id
             AND b.event_time >= p.cart_time - INTERVAL 30 DAY AND b.event_time < p.cart_time) AS bb
           FROM pend48 p WHERE p.cart_time >= TIMESTAMP '2019-11-01')
SELECT coalesce(m, '전체'), COUNT(*), 100.0 * AVG(bb::INT), 100.0 * AVG(wasted::INT) FILTER (WHERE bb),
       100.0 * AVG(wasted::INT) FILTER (WHERE NOT bb), AVG(wasted::INT) FILTER (WHERE bb) / AVG(wasted::INT) FILTER (WHERE NOT bb)
FROM x GROUP BY ROLLUP (m) ORDER BY m NULLS LAST""")
con.execute("CREATE TABLE h67 AS SELECT * FROM h6 WHERE cart_time >= TIMESTAMP '2019-11-01'")
q("10-2 H6 H7 대기쌍 비중 낭비율", """
SELECT reviewed OR returned AS cb, bought_before, COUNT(*), 100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 100.0 * AVG(wasted::INT)
FROM h67 GROUP BY 1, 2 ORDER BY 1 DESC, 2 DESC""")
q("14-1 달 등급 대기쌍 비중 낭비율 싼상품 나머지", """
WITH t AS (SELECT m, wasted, cart_price, (reviewed OR returned)::INT + bought_before::INT AS sg FROM h67)
SELECT coalesce(m, '전체'), 3 - sg AS tier, COUNT(*), 100.0 * COUNT(*) / SUM(COUNT(*)) OVER (PARTITION BY m),
       100.0 * AVG(wasted::INT),
       100.0 * AVG(wasted::INT) FILTER (WHERE cart_price > 0 AND cart_price <= 1.73),
       100.0 * AVG(wasted::INT) FILTER (WHERE cart_price > 1.73)
FROM t GROUP BY ROLLUP (m), sg HAVING sg IS NOT NULL ORDER BY m NULLS LAST, tier""")
q("13-2 달 싼낭비율 비싼낭비율 배수", """
WITH x AS (SELECT m, wasted, cart_price FROM pend48 WHERE cart_price > 0)
SELECT coalesce(m, '전체'), 100.0 * AVG(wasted::INT) FILTER (WHERE cart_price <= 1.73),
       100.0 * AVG(wasted::INT) FILTER (WHERE cart_price > 5.56),
       AVG(wasted::INT) FILTER (WHERE cart_price <= 1.73) / AVG(wasted::INT) FILTER (WHERE cart_price > 5.56)
FROM x GROUP BY ROLLUP (m) ORDER BY m NULLS LAST""")
q("13-3 H6 H7 싼조각 비싼조각 싼낭비율 비싼낭비율 배수", """
WITH x AS (SELECT * FROM h67 WHERE cart_price > 0)
SELECT reviewed OR returned AS cb, bought_before,
  100.0 * COUNT(*) FILTER (WHERE cart_price <= 1.73) / SUM(COUNT(*)) OVER (),
  100.0 * COUNT(*) FILTER (WHERE cart_price > 5.56) / SUM(COUNT(*)) OVER (),
  100.0 * AVG(wasted::INT) FILTER (WHERE cart_price <= 1.73), 100.0 * AVG(wasted::INT) FILTER (WHERE cart_price > 5.56),
  AVG(wasted::INT) FILTER (WHERE cart_price <= 1.73) / AVG(wasted::INT) FILTER (WHERE cart_price > 5.56)
FROM x GROUP BY 1, 2 ORDER BY 1 DESC, 2 DESC""")

# ---------------------------------------------------------------------
# sql/11: H8, sql/12: H9, sql/15: H11
# ---------------------------------------------------------------------
q("11-1 조회횟수 대기쌍 비중 낭비율", """
WITH x AS (SELECT p.wasted, (SELECT COUNT(*) FROM views v WHERE v.user_id = p.user_id AND v.product_id = p.product_id
             AND v.event_time >= p.cart_time - INTERVAL 7 DAY AND v.event_time < p.cart_time) AS nv
           FROM pend48 p WHERE p.cart_time >= TIMESTAMP '2019-10-08')
SELECT CASE WHEN nv = 0 THEN '1_0회' WHEN nv = 1 THEN '2_1회' WHEN nv <= 3 THEN '3_2~3회' ELSE '4_4회이상' END,
       COUNT(*), 100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 100.0 * AVG(wasted::INT) FROM x GROUP BY 1 ORDER BY 1""")
q("12-1 시간대", """SELECT hour(cart_time) // 4 * 4 AS h, COUNT(*), 100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 100.0 * AVG(wasted::INT)
FROM pend48 GROUP BY 1 ORDER BY 1""")
q("12-1 요일(1=월)", """SELECT isodow(cart_time), COUNT(*), 100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 100.0 * AVG(wasted::INT)
FROM pend48 GROUP BY 1 ORDER BY 1""")
q("15-1 달 구매 담기없이산구매 비율 한번도안담음", """
WITH fp AS (SELECT user_id, product_id, MIN(event_time) AS bt FROM buys GROUP BY 1, 2)
SELECT coalesce(strftime(fp.bt, '%Y-%m'), '전체'), COUNT(*), COUNT(*) FILTER (WHERE c.cart_time IS NULL OR c.cart_time > fp.bt),
       100.0 * COUNT(*) FILTER (WHERE c.cart_time IS NULL OR c.cart_time > fp.bt) / COUNT(*), COUNT(*) FILTER (WHERE c.cart_time IS NULL)
FROM fp LEFT JOIN pairs c USING (user_id, product_id) WHERE fp.bt >= TIMESTAMP '2019-10-08'
GROUP BY ROLLUP (strftime(fp.bt, '%Y-%m')) ORDER BY 1""")

# ---------------------------------------------------------------------
# sql/19: 빼기의 뜻
# ---------------------------------------------------------------------
con.execute("""CREATE TABLE g19 AS
WITH b AS (SELECT *, cart_time + INTERVAL 48 HOUR AS s, least(fs, fsim) AS fb, least(fs, fsim, fr) AS res FROM ct),
g AS (SELECT *, CASE WHEN res IS NULL OR res >= s THEN '1_대기 쌍'
                     WHEN fr < s AND (fb IS NULL OR fb >= s) THEN '2_뺀 쌍' END AS grp FROM b)
SELECT g.*, CASE WHEN grp = '2_뺀 쌍' THEN EXISTS (SELECT 1 FROM carts c WHERE c.user_id = g.user_id
         AND c.product_id = g.product_id AND c.event_time > g.fr AND c.event_time < g.s) END AS recarted
FROM g WHERE grp IS NOT NULL""")
q("19-1·19-2 무리 다시담음 쌍 비중 7일구매 비율 같은상품 같은카테고리만", """
SELECT grp, recarted, COUNT(*), 100.0 * COUNT(*) / SUM(COUNT(*)) OVER (PARTITION BY grp),
       COUNT(*) FILTER (WHERE fb < s + INTERVAL 7 DAY), 100.0 * COUNT(*) FILTER (WHERE fb < s + INTERVAL 7 DAY) / COUNT(*),
       100.0 * COUNT(*) FILTER (WHERE fs < s + INTERVAL 7 DAY) / COUNT(*),
       100.0 * COUNT(*) FILTER (WHERE (fs IS NULL OR fs >= s + INTERVAL 7 DAY) AND fsim < s + INTERVAL 7 DAY) / COUNT(*)
FROM g19 GROUP BY 1, 2 ORDER BY 1, 2""")
q("19-2 뺀 쌍 전체: 쌍 같은상품(수, %) 같은카테고리만(수, %)", """
SELECT COUNT(*), COUNT(*) FILTER (WHERE fs < s + INTERVAL 7 DAY), 100.0 * COUNT(*) FILTER (WHERE fs < s + INTERVAL 7 DAY) / COUNT(*),
       COUNT(*) FILTER (WHERE (fs IS NULL OR fs >= s + INTERVAL 7 DAY) AND fsim < s + INTERVAL 7 DAY),
       100.0 * COUNT(*) FILTER (WHERE (fs IS NULL OR fs >= s + INTERVAL 7 DAY) AND fsim < s + INTERVAL 7 DAY) / COUNT(*)
FROM g19 WHERE grp = '2_뺀 쌍'""")
q("19-3 튀는 구간 상위", """
WITH h AS (SELECT floor((epoch(fr) - epoch(cart_time)) / 3600)::INT AS hr, COUNT(*) AS n FROM ct WHERE fr IS NOT NULL GROUP BY 1),
s AS (SELECT hr, n, (coalesce(lag(n, 2) OVER w, 0) + coalesce(lag(n, 1) OVER w, 0) + coalesce(lead(n, 1) OVER w, 0)
                    + coalesce(lead(n, 2) OVER w, 0)) / 4.0 AS nb FROM h WINDOW w AS (ORDER BY hr))
SELECT hr, n, round(n / nb, 2) FROM s WHERE hr >= 3 ORDER BY n / nb DESC LIMIT 6""")

# ---------------------------------------------------------------------
# sql/20: 같은 카테고리의 넓이
# ---------------------------------------------------------------------
q("20-1 번호수 중앙값 최대 100개이상쌍% 500개이상쌍% 쌍가중평균", """
WITH c AS (SELECT cat_first AS category_id, COUNT(*) AS pairs, COUNT(DISTINCT product_id) AS products FROM pairs GROUP BY 1)
SELECT COUNT(*), quantile_cont(products, 0.5), MAX(products),
       100.0 * SUM(pairs) FILTER (WHERE products >= 100) / SUM(pairs), 100.0 * SUM(pairs) FILTER (WHERE products >= 500) / SUM(pairs),
       SUM(pairs * products) / SUM(pairs) FROM c""")
q("20-2 이름 남은 번호 수, 담긴 쌍, 번호당 이름 종류 최대", """
WITH n AS (SELECT category_id, COUNT(DISTINCT category_code) AS k FROM ev WHERE category_code IS NOT NULL GROUP BY 1)
SELECT COUNT(DISTINCT n.category_id), COUNT(*), MAX(n.k) FROM n JOIN pairs f ON f.cat_first = n.category_id""")
con.execute("CREATE TABLE carts2 AS SELECT user_id, event_time, user_session, rowid AS rid FROM ev WHERE event_type = 'cart'")
con.execute("""CREATE TABLE eps48 AS
WITH c AS (SELECT user_id, event_time, user_session, rid,
                  event_time - lag(event_time) OVER (PARTITION BY user_id ORDER BY event_time, rid) AS gap FROM carts2),
     e AS (SELECT *, SUM(CASE WHEN gap IS NULL OR gap >= INTERVAL 48 HOUR THEN 1 ELSE 0 END)
                       OVER (PARTITION BY user_id ORDER BY event_time, rid ROWS UNBOUNDED PRECEDING) AS ep FROM c)
SELECT user_id, ep, MIN(event_time) AS ep_start, MAX(event_time) AS ep_end, MAX(event_time) + INTERVAL 48 HOUR AS send_time,
       arg_max_null(user_session, (event_time, rid)) AS last_session
FROM e GROUP BY 1, 2""")
q("20-3 무리 알림 상품 통당 엄격같은 느슨같은 엄격포함 느슨포함", """
WITH a AS (SELECT e.user_id, e.ep, e.ep_start, e.ep_end, e.send_time, e.last_session,
    COUNT(*) FILTER (WHERE least(p.fs, p.fr) IS NULL OR least(p.fs, p.fr) >= e.send_time) AS pend,
    COUNT(*) FILTER (WHERE (least(p.fs, p.fr) IS NULL OR least(p.fs, p.fr) >= e.send_time) AND p.fs < e.send_time + INTERVAL 7 DAY) AS bs,
    COUNT(*) FILTER (WHERE (least(p.fs, p.fr) IS NULL OR least(p.fs, p.fr) >= e.send_time)
        AND (p.fs < e.send_time + INTERVAL 7 DAY OR (p.fsim >= e.send_time AND p.fsim < e.send_time + INTERVAL 7 DAY))) AS ba
  FROM eps48 e JOIN pt p ON p.user_id = e.user_id AND p.cart_time >= e.ep_start AND p.cart_time <= e.ep_end
  WHERE e.send_time < TIMESTAMP '2020-02-23' GROUP BY 1, 2, 3, 4, 5, 6),
s AS (SELECT a.*, CASE WHEN a.ep_start < TIMESTAMP '2019-11-01' THEN '0_10월'
    WHEN EXISTS (SELECT 1 FROM sess x WHERE x.user_id = a.user_id AND x.s0 > a.ep_end AND x.s0 < a.send_time AND x.user_session <> a.last_session)
      OR EXISTS (SELECT 1 FROM buys b WHERE b.user_id = a.user_id AND b.event_time >= a.ep_start - INTERVAL 30 DAY AND b.event_time < a.ep_start)
    THEN '1_신호있음' ELSE '2_신호없음' END AS tier FROM a WHERE a.pend > 0)
SELECT coalesce(tier, '전체'), COUNT(*), SUM(pend), AVG(pend), 100.0 * AVG((bs > 0)::INT), 100.0 * AVG((bs = pend)::INT),
       100.0 * AVG((ba > 0)::INT), 100.0 * AVG((ba = pend)::INT)
FROM s GROUP BY ROLLUP (tier) ORDER BY tier NULLS LAST""")

# ---------------------------------------------------------------------
# sql/21: 2월 0원
# ---------------------------------------------------------------------
q("21-1 파일 행동 0원행 음수행 상품", """
SELECT source_file, event_type, COUNT(*) FILTER (WHERE price = 0), COUNT(*) FILTER (WHERE price < 0), COUNT(DISTINCT product_id)
FROM ev WHERE price <= 0 GROUP BY 1, 2 ORDER BY MIN(event_time), 2""")
q("21-2 발송달 알림 0원포함 0원만 비율", """
WITH a AS (SELECT e.send_time,
    COUNT(*) FILTER (WHERE least(p.fs, p.fsim, p.fr) IS NULL OR least(p.fs, p.fsim, p.fr) >= e.send_time) AS pend,
    COUNT(*) FILTER (WHERE (least(p.fs, p.fsim, p.fr) IS NULL OR least(p.fs, p.fsim, p.fr) >= e.send_time) AND p.cart_price <= 0) AS pz
  FROM eps48 e JOIN pt p ON p.user_id = e.user_id AND p.cart_time >= e.ep_start AND p.cart_time <= e.ep_end
  WHERE e.send_time < TIMESTAMP '2020-02-23' GROUP BY e.user_id, e.ep, e.send_time)
SELECT coalesce(strftime(send_time, '%Y-%m'), '전체'), COUNT(*), COUNT(*) FILTER (WHERE pz > 0), COUNT(*) FILTER (WHERE pz = pend),
       100.0 * COUNT(*) FILTER (WHERE pz = pend) / COUNT(*)
FROM a WHERE pend > 0 GROUP BY ROLLUP (strftime(send_time, '%Y-%m')) ORDER BY 1""")

# ---------------------------------------------------------------------
# sql/22: H12 첫 장바구니 코호트
# ---------------------------------------------------------------------
q("22-1 산손님 2번이상 비율 3번이상% 산날수중앙값", """
WITH d AS (SELECT user_id, COUNT(DISTINCT CAST(event_time AS DATE)) AS k FROM buys GROUP BY 1)
SELECT COUNT(*), COUNT(*) FILTER (WHERE k >= 2), 100.0 * AVG((k >= 2)::INT), 100.0 * AVG((k >= 3)::INT), quantile_cont(k, 0.5) FROM d""")
q("22-2 기준일 묶음 무리 사람 4주누적 8주누적 2주째 9주째", """
WITH fc AS (SELECT user_id, MIN(event_time) AS fc FROM carts GROUP BY 1),
c AS (SELECT *, strftime(fc, '%Y-%m') AS cohort FROM fc
      WHERE (fc >= TIMESTAMP '2019-11-01' AND fc < TIMESTAMP '2019-12-29') OR (fc >= TIMESTAMP '2020-01-01' AND fc < TIMESTAMP '2020-01-26')),
u AS (SELECT c.user_id, c.cohort,
        bool_or(coalesce(b.event_time < c.fc + INTERVAL 1 DAY, false)) AS d1,
        bool_or(coalesce(b.event_time < c.fc + INTERVAL 3 DAY, false)) AS d3,
        bool_or(coalesce(b.event_time < c.fc + INTERVAL 7 DAY, false)) AS d7,
        bool_or(coalesce(floor((epoch(b.event_time) - epoch(c.fc)) / 604800) + 1 = 2, false)) AS w2,
        bool_or(coalesce(floor((epoch(b.event_time) - epoch(c.fc)) / 604800) + 1 = 9, false)) AS w9,
        bool_or(coalesce(floor((epoch(b.event_time) - epoch(c.fc)) / 604800) + 1 BETWEEN 2 AND 5, false)) AS c4,
        bool_or(coalesce(floor((epoch(b.event_time) - epoch(c.fc)) / 604800) + 1 BETWEEN 2 AND 9, false)) AS c8
      FROM c LEFT JOIN buys b ON b.user_id = c.user_id AND b.event_time >= c.fc AND b.event_time < c.fc + INTERVAL 63 DAY
      GROUP BY 1, 2),
s AS (SELECT d.days, u.*, CASE d.days WHEN 1 THEN d1 WHEN 3 THEN d3 ELSE d7 END AS bf FROM u CROSS JOIN (VALUES (1), (3), (7)) d(days))
SELECT days, cohort, CASE WHEN bf THEN '산' ELSE '버린' END, COUNT(*), 100.0 * AVG(c4::INT),
       CASE WHEN cohort <> '2020-01' THEN 100.0 * AVG(c8::INT) END, 100.0 * AVG(w2::INT),
       CASE WHEN cohort <> '2020-01' THEN 100.0 * AVG(w9::INT) END
FROM s GROUP BY 1, 2, bf ORDER BY 1, 2, bf DESC""")

# ---------------------------------------------------------------------
# sql/29: V5 중복
# ---------------------------------------------------------------------
q("29-1 파일 행동 원본 중복제거 중복% 원본0원이하 제거0원이하", """
WITH d AS (SELECT source_file, event_type, price, COUNT(*) AS n FROM ev
           GROUP BY source_file, event_time, event_type, product_id, user_id, user_session, price)
SELECT source_file, event_type, SUM(n)::BIGINT, COUNT(*), 100.0 * (SUM(n) - COUNT(*)) / SUM(n),
       SUM(n) FILTER (WHERE price <= 0)::BIGINT, COUNT(*) FILTER (WHERE price <= 0)
FROM d GROUP BY 1, 2 ORDER BY MIN(source_file), 2""")
q("29-2 2초이하 0초 1~2초 3~60초", """
WITH g AS (SELECT epoch(event_time) - epoch(lag(event_time) OVER (PARTITION BY user_id, product_id ORDER BY event_time)) AS gap FROM rems)
SELECT COUNT(*) FILTER (WHERE gap <= 2), COUNT(*) FILTER (WHERE gap = 0), COUNT(*) FILTER (WHERE gap > 0 AND gap <= 2),
       COUNT(*) FILTER (WHERE gap > 2 AND gap <= 60) FROM g""")
q("29-3 조회횟수(중복 1번) 대기쌍 비중 낭비율", """
WITH x AS (SELECT p.wasted, (SELECT COUNT(DISTINCT (v.event_time, v.user_session)) FROM views v WHERE v.user_id = p.user_id
             AND v.product_id = p.product_id AND v.event_time >= p.cart_time - INTERVAL 7 DAY AND v.event_time < p.cart_time) AS nv
           FROM pend48 p WHERE p.cart_time >= TIMESTAMP '2019-10-08')
SELECT CASE WHEN nv = 0 THEN '1_0회' WHEN nv = 1 THEN '2_1회' WHEN nv <= 3 THEN '3_2~3회' ELSE '4_4회이상' END,
       COUNT(*), 100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 100.0 * AVG(wasted::INT) FROM x GROUP BY 1 ORDER BY 1""")
print(f"\n끝 ({time.time() - t0:.0f}초)")

# ---------------------------------------------------------------------
# 결과 기록
# ---------------------------------------------------------------------
# 실행: 2026-11-11, 약 60초
#   sql/04(4-3·4-4), 05(5-1), 06, 09(9-2 ~ 9-4), 10(10-1·10-2), 11, 12, 13(13-2·13-3), 14, 15, 19(19-1 ~ 19-3),
#   20(20-1 ~ 20-3), 21(21-1·21-2), 22(22-1·22-2), 29(29-1 ~ 29-3)의 결과 주석과 모두 같다(반올림 차이 안)
#   19-2 뺀 쌍 전체: 941,846쌍 중 같은 상품 11,880쌍(1.26%), 같은 카테고리만 59,498쌍(6.32%)
#   22-2 1월 4주: 산 손님 1,074/12,443(8.63%) ÷ 버린 손님 1,684/39,878(4.22%) = 2.044배

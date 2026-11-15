# =====================================================================
# 검증 V4 추가 대조: 결론 ①·④·⑤, A/B 대조군 예상값, V8 (d), V3-7을 Python으로 계산
# 왜: V4는 미리 정한 5개(행 수, M1, D1, H6, 48시간 알림)를 대조했다. 여기서는
#     결론 ①(모든 T), ④(신호 있음 2.4배), ⑤(H12 코호트), A/B 대조군 예상값, V8 (d)도 SQL을 거치지 않고
#     다시 계산한다. 11은 대조가 아니라 새 검증(V3-7, 알림 단위 '돌아옴' 확인용 정의)이다.
#     통과 기준은 V4와 같다(개수는 정확히 같고, 비율은 소수 둘째 자리까지 같다).
# 실행: 프로젝트 폴더에서 python python/V4_추가_대조.py  (duckdb 필요, 원본 CSV는 data/raw)
# 결과(2026-11-10, 약 45초): 6 ~ 10은 SQL과 모두 같음, 11은 새 계산
#   6. 결론 ④ 신호 있음 93,721통 / 엄격 9,770 (10.42%), 신호 없음 212,513통 / 9,368 (4.41%), 높음 10,888통
#   7. 결론 ⑤ 11월 산 20,657명 9.24% / 13.61%, 버린 56,145명 5.42% / 7.08%
#            12월 산 14,838명 6.36% / 10.46%, 버린 42,686명 3.65% / 5.32%
#            1월 산 12,443명 8.63%, 버린 39,878명 4.22% (4주)
#   8. A/B 첫 장바구니 179,118명 8.76% / 그 밖의 손님 30,404명 22.44% / 전체 209,522명 10.75%
#   9. V8 (d) 남은 상품 2,064,078개(가격 있음 2,045,478) / 가격 합계 11,103,155 / 그중 알아서 산 598,767 (5.39%)
#      같은 상품을 개수로 세면 6.42% / 같은 기간 구매 1,227,792건, 가격 합계 6,058,530 → sql/31과 같음
#  10. 결론 ① D1 모든 T(1시간 2,798,528쌍 18.86% … 48시간 2,106,808쌍 7.48%, 72시간 2,009,355쌍 6.12%)와
#      D3 모든 T(1시간 615,068통 15.95 / 11.35 / 14.22% … 48시간 435,772통 5.57 / 3.21 / 4.66%) → SQL과 같음
#      (같은 초 담기의 순서를 정하기 전에는 1시간 알림이 615,069통으로 1통 많았다)
#  11. V3-7 돌아옴 주 정의 93,721통 10.42% / 212,513통 4.41% → 2.365배
#            확인용 정의 77,038통 11.75% / 229,196통 4.40% → 2.668배
# =====================================================================
import sys, time
import duckdb

RAW = sys.argv[1] if len(sys.argv) > 1 else "data/raw"
FILES = ["2019-Oct", "2019-Nov", "2019-Dec", "2020-Jan", "2020-Feb"]
con = duckdb.connect()
con.execute("SET threads = 2")
con.execute("SET preserve_insertion_order = true")
t0 = time.time()

def q(title, sql):
    print(f"\n## {title}  ({time.time() - t0:.0f}초)")
    print(con.execute(sql).fetchdf().to_string(index=False))

parts = []
for f in FILES:
    parts.append(f"""
    SELECT strptime(replace(event_time, ' UTC', ''), '%Y-%m-%d %H:%M:%S') AS event_time,
           event_type, product_id, category_id, price, user_id, user_session
    FROM read_csv('{RAW}/{f}.csv', header = true,
                  columns = {{'event_time':'VARCHAR','event_type':'VARCHAR','product_id':'BIGINT',
                             'category_id':'BIGINT','category_code':'VARCHAR','brand':'VARCHAR',
                             'price':'DOUBLE','user_id':'BIGINT','user_session':'VARCHAR'}})""")
con.execute("CREATE TABLE ev AS " + " UNION ALL ".join(parts))
con.execute("CREATE TABLE buys AS SELECT user_id, product_id, category_id, event_time FROM ev WHERE event_type = 'purchase'")
con.execute("CREATE TABLE rems AS SELECT user_id, product_id, event_time FROM ev WHERE event_type = 'remove_from_cart'")
con.execute("CREATE TABLE carts AS SELECT user_id, event_time, user_session, rowid AS rid FROM ev WHERE event_type = 'cart'")
con.execute("CREATE TABLE sess AS SELECT user_id, user_session, MIN(event_time) AS s0 FROM ev WHERE user_session IS NOT NULL GROUP BY 1, 2")

# 처음 담기(손님 × 상품): 처음 담은 기록의 카테고리, 담은 뒤 30일 안 결론 시각(D3·A/B와 같은 정의)
con.execute("""
CREATE TABLE pairs AS
SELECT user_id, product_id, MIN(event_time) AS cart_time,
       arg_min_null(category_id, (event_time, rowid)) AS cat
FROM ev WHERE event_type = 'cart' GROUP BY 1, 2
""")
con.execute("""
CREATE TABLE pt AS
WITH s AS (SELECT p.user_id, p.product_id, MIN(x.event_time) t FROM pairs p JOIN buys x
             ON x.user_id = p.user_id AND x.product_id = p.product_id
            AND x.event_time >= p.cart_time AND x.event_time < p.cart_time + INTERVAL 30 DAY GROUP BY 1, 2),
     c AS (SELECT p.user_id, p.product_id, MIN(x.event_time) t FROM pairs p JOIN buys x
             ON x.user_id = p.user_id AND x.category_id = p.cat AND x.product_id <> p.product_id
            AND x.event_time >= p.cart_time AND x.event_time < p.cart_time + INTERVAL 30 DAY GROUP BY 1, 2),
     r AS (SELECT p.user_id, p.product_id, MIN(x.event_time) t FROM pairs p JOIN rems x
             ON x.user_id = p.user_id AND x.product_id = p.product_id
            AND x.event_time >= p.cart_time AND x.event_time < p.cart_time + INTERVAL 30 DAY GROUP BY 1, 2)
SELECT p.*, s.t AS fs, c.t AS fsim, r.t AS fr
FROM pairs p LEFT JOIN s USING (user_id, product_id) LEFT JOIN c USING (user_id, product_id)
             LEFT JOIN r USING (user_id, product_id)
""")

def episodes(hours):
    """담기 기록을 시간순으로 놓고 hours 이상 떨어지면 새 구간. 발송 = 마지막 담기 + hours.
    같은 초에 찍힌 담기는 원본 줄 순서(rid)로 줄 세운다. 간격을 재는 순서와 구간 번호를 매기는 순서가
    다르면, 같은 초의 담기 두 줄이 서로 다른 구간으로 갈라져 같은 상품이 두 구간에 들어갈 수 있다."""
    con.execute(f"DROP TABLE IF EXISTS eps")
    con.execute(f"""
    CREATE TABLE eps AS
    WITH c AS (SELECT user_id, event_time, user_session, rid,
                      event_time - lag(event_time) OVER (PARTITION BY user_id ORDER BY event_time, rid) AS gap
               FROM carts),
         e AS (SELECT *, SUM(CASE WHEN gap IS NULL OR gap >= INTERVAL {hours} HOUR THEN 1 ELSE 0 END)
                           OVER (PARTITION BY user_id ORDER BY event_time, rid ROWS UNBOUNDED PRECEDING) AS ep
               FROM c)
    SELECT user_id, ep, MIN(event_time) AS ep_start, MAX(event_time) AS ep_end,
           MAX(event_time) + INTERVAL {hours} HOUR AS send_time,
           arg_max_null(user_session, (event_time, rid)) AS last_session  -- 마지막 담기의 접속(비어 있으면 빈 채로)
    FROM e GROUP BY 1, 2
    """)

# ---------------------------------------------------------------------
# 6. 결론 ④: 48시간 알림, 11월 이후 구간, 신호 있음 / 없음 (sql/16 16-7, sql/18)
#   돌아옴: 구간 마지막 담기 뒤 ~ 발송 전에, 마지막 담기 접속과 다른 접속을 새로 시작
#   최근 구매: 구간 첫 담기 전 30일 안에 구매
# ---------------------------------------------------------------------
episodes(48)
q("6. 결론 ④ 신호 있음 / 없음", """
WITH a AS (
    SELECT e.user_id, e.ep, e.ep_start, e.ep_end, e.send_time, e.last_session,
           COUNT(*) FILTER (WHERE least(p.fs, p.fsim, p.fr) IS NULL OR least(p.fs, p.fsim, p.fr) >= e.send_time) AS n,
           COUNT(*) FILTER (WHERE (least(p.fs, p.fsim, p.fr) IS NULL OR least(p.fs, p.fsim, p.fr) >= e.send_time)
                              AND least(p.fs, p.fsim) < e.send_time + INTERVAL 7 DAY)                       AS b
    FROM eps e JOIN pt p ON p.user_id = e.user_id AND p.cart_time >= e.ep_start AND p.cart_time <= e.ep_end
    WHERE e.send_time < TIMESTAMP '2020-02-23' AND e.ep_start >= TIMESTAMP '2019-11-01'
    GROUP BY 1, 2, 3, 4, 5, 6),
s AS (
    SELECT a.*,
           EXISTS (SELECT 1 FROM sess x WHERE x.user_id = a.user_id AND x.s0 > a.ep_end
                     AND x.s0 < a.send_time AND x.user_session <> a.last_session) AS returned,
           EXISTS (SELECT 1 FROM buys x WHERE x.user_id = a.user_id
                     AND x.event_time >= a.ep_start - INTERVAL 30 DAY AND x.event_time < a.ep_start) AS bought_before
    FROM a WHERE n > 0)
SELECT CASE WHEN returned OR bought_before THEN '신호 있음' ELSE '신호 없음' END AS grp,
       COUNT(*) AS alerts, COUNT(*) FILTER (WHERE b > 0) AS strict_bought,
       ROUND(100.0 * COUNT(*) FILTER (WHERE b > 0) / COUNT(*), 2) AS strict_pct,
       COUNT(*) FILTER (WHERE returned AND bought_before) AS high_tier
FROM s GROUP BY 1 ORDER BY 1
""")

# ---------------------------------------------------------------------
# 7. 결론 ⑤: H12 첫 장바구니 코호트, 7일로 나눔 (sql/22)
#   처음 담은 때(손님의 첫 담기)로 묶고, 처음 담은 뒤 7일 안에 샀으면 '산 손님'
#   2~9주째(1월 묶음은 2~5주째) 안에 산 적이 있는 비율
# ---------------------------------------------------------------------
q("7. 결론 ⑤ 코호트 (7일 기준)", """
WITH fc AS (SELECT user_id, MIN(event_time) AS first_cart FROM carts GROUP BY 1),
c AS (SELECT *, strftime(first_cart, '%Y-%m') AS cohort FROM fc
      WHERE (first_cart >= TIMESTAMP '2019-11-01' AND first_cart < TIMESTAMP '2019-12-29')
         OR (first_cart >= TIMESTAMP '2020-01-01' AND first_cart < TIMESTAMP '2020-01-26')),
u AS (SELECT c.user_id, c.cohort,
             bool_or(coalesce(b.event_time < c.first_cart + INTERVAL 7 DAY, false)) AS bought7,
             bool_or(coalesce(b.event_time >= c.first_cart + INTERVAL 7 DAY
                              AND b.event_time < c.first_cart + INTERVAL 35 DAY, false)) AS wk2_5,
             bool_or(coalesce(b.event_time >= c.first_cart + INTERVAL 7 DAY
                              AND b.event_time < c.first_cart + INTERVAL 63 DAY, false)) AS wk2_9
      FROM c LEFT JOIN buys b ON b.user_id = c.user_id AND b.event_time >= c.first_cart
                             AND b.event_time < c.first_cart + INTERVAL 63 DAY
      GROUP BY 1, 2)
SELECT cohort, CASE WHEN bought7 THEN '산 손님' ELSE '버린 손님' END AS grp, COUNT(*) AS users,
       ROUND(100.0 * COUNT(*) FILTER (WHERE wk2_5) / COUNT(*), 2) AS cum_4wk,
       CASE WHEN cohort <> '2020-01' THEN ROUND(100.0 * COUNT(*) FILTER (WHERE wk2_9) / COUNT(*), 2) END AS cum_8wk
FROM u GROUP BY 1, 2 ORDER BY 1, 2 DESC
""")

# ---------------------------------------------------------------------
# 8. A/B 대조군 예상값 (sql/23)
#   4시간 구간, 발송(넣는 시점)이 2019-11-01 ~ 2020-02-14, 남은 상품이 있는 구간 중 손님마다 처음 한 번
#   주 지표: 넣을 때 남은 상품(같은 상품 또는 같은 카테고리)을 14일 안에 산 손님 비율
#   층: 넣은 구간의 첫 담기가 그 손님의 데이터 속 첫 담기인가
# ---------------------------------------------------------------------
episodes(4)
q("8. A/B 대조군 예상값", """
WITH a AS (
    SELECT e.user_id, e.ep, e.ep_start, e.send_time,
           COUNT(*) FILTER (WHERE least(p.fs, p.fsim, p.fr) IS NULL OR least(p.fs, p.fsim, p.fr) >= e.send_time) AS n,
           COUNT(*) FILTER (WHERE (least(p.fs, p.fsim, p.fr) IS NULL OR least(p.fs, p.fsim, p.fr) >= e.send_time)
                              AND least(p.fs, p.fsim) < e.send_time + INTERVAL 14 DAY)                      AS b
    FROM eps e JOIN pt p ON p.user_id = e.user_id AND p.cart_time >= e.ep_start AND p.cart_time <= e.ep_end
    WHERE e.send_time >= TIMESTAMP '2019-11-01' AND e.send_time < TIMESTAMP '2020-02-15'
    GROUP BY 1, 2, 3, 4),
f AS (SELECT * FROM a WHERE n > 0 QUALIFY row_number() OVER (PARTITION BY user_id ORDER BY send_time) = 1),
fc AS (SELECT user_id, MIN(event_time) AS first_cart FROM carts GROUP BY 1)
SELECT coalesce(CASE WHEN f.ep_start = fc.first_cart THEN '1_첫 장바구니 손님' ELSE '2_그 밖의 손님' END, '전체') AS stratum,
       COUNT(*) AS people, ROUND(100.0 * COUNT(*) FILTER (WHERE b > 0) / COUNT(*), 2) AS bought_14d_pct
FROM f JOIN fc USING (user_id)
GROUP BY ROLLUP (CASE WHEN f.ep_start = fc.first_cart THEN '1_첫 장바구니 손님' ELSE '2_그 밖의 손님' END)
ORDER BY 1
""")
# ---------------------------------------------------------------------
# 9. V8 (d) 기회의 크기 대조 + 같은 상품을 개수로 센 비중 (sql/31 31-4)
#   48시간 알림의 남은 상품: 담을 때 가격 합계와 그중 알림 없이 7일 안에 산 상품의 가격 비중
#   같은 상품들을 개수로 세면 몇 %인지도 함께 본다(가격 비중과 같은 대상끼리 비교하려고)
# ---------------------------------------------------------------------
episodes(48)
con.execute("""CREATE TABLE price_first AS
SELECT user_id, product_id, arg_min_null(price, (event_time, rowid)) AS price
FROM ev WHERE event_type = 'cart' GROUP BY 1, 2""")
q("9. V8 (d) 가격 합계와 개수 비중", """
WITH it AS (
    SELECT f.price,
           coalesce(least(p.fs, p.fsim) < e.send_time + INTERVAL 7 DAY, false) AS bought
    FROM eps e JOIN pt p ON p.user_id = e.user_id AND p.cart_time >= e.ep_start AND p.cart_time <= e.ep_end
    JOIN price_first f ON f.user_id = p.user_id AND f.product_id = p.product_id
    WHERE e.send_time < TIMESTAMP '2020-02-23'
      AND (least(p.fs, p.fsim, p.fr) IS NULL OR least(p.fs, p.fsim, p.fr) >= e.send_time)),
b AS (SELECT DISTINCT event_time, product_id, user_id, user_session, price FROM ev
      WHERE event_type = 'purchase' AND event_time < TIMESTAMP '2020-02-23' AND price > 0)
SELECT COUNT(*) AS items, COUNT(*) FILTER (WHERE price > 0) AS priced,
       ROUND(SUM(price) FILTER (WHERE price > 0)) AS value,
       ROUND(SUM(price) FILTER (WHERE price > 0 AND bought)) AS value_bought,
       ROUND(100.0 * SUM(price) FILTER (WHERE price > 0 AND bought) / SUM(price) FILTER (WHERE price > 0), 2) AS value_share,
       ROUND(100.0 * COUNT(*) FILTER (WHERE price > 0 AND bought) / COUNT(*) FILTER (WHERE price > 0), 2) AS count_share,
       (SELECT COUNT(*) FROM b) AS buy_rows, (SELECT ROUND(SUM(price)) FROM b) AS buy_value
FROM it
""")
# ---------------------------------------------------------------------
# 10. 결론 ① 대조: D1 모든 T(쌍 단위), D3 모든 T(알림 단위 엄격·느슨·중간값)
#   D1: 2020-02-20 전에 처음 담은 쌍, 담은 뒤 10일까지의 결론 시각, 카테고리는 그 쌍의 가장 작은 번호(sql/03)
# ---------------------------------------------------------------------
con.execute("""CREATE TABLE pairs_min AS
SELECT user_id, product_id, MIN(event_time) AS cart_time, MIN(category_id) AS cat
FROM ev WHERE event_type = 'cart' GROUP BY 1, 2""")
con.execute("""CREATE TABLE ct AS
WITH p AS (SELECT * FROM pairs_min WHERE cart_time < TIMESTAMP '2020-02-20'),
s AS (SELECT p.user_id, p.product_id, MIN(x.event_time) t FROM p JOIN buys x
        ON x.user_id = p.user_id AND x.product_id = p.product_id
       AND x.event_time >= p.cart_time AND x.event_time < p.cart_time + INTERVAL 10 DAY GROUP BY 1, 2),
c AS (SELECT p.user_id, p.product_id, MIN(x.event_time) t FROM p JOIN buys x
        ON x.user_id = p.user_id AND x.category_id = p.cat AND x.product_id <> p.product_id
       AND x.event_time >= p.cart_time AND x.event_time < p.cart_time + INTERVAL 10 DAY GROUP BY 1, 2),
r AS (SELECT p.user_id, p.product_id, MIN(x.event_time) t FROM p JOIN rems x
        ON x.user_id = p.user_id AND x.product_id = p.product_id
       AND x.event_time >= p.cart_time AND x.event_time < p.cart_time + INTERVAL 10 DAY GROUP BY 1, 2)
SELECT p.*, s.t fs, c.t fsim, r.t fr FROM p LEFT JOIN s USING (user_id, product_id)
       LEFT JOIN c USING (user_id, product_id) LEFT JOIN r USING (user_id, product_id)""")
q("10-1. 결론 ① 쌍 단위(D1) 모든 T", """
WITH t(hours) AS (VALUES (1), (3), (4), (6), (10), (12), (24), (48), (72)),
x AS (SELECT t.hours, c.cart_time + to_hours(t.hours) AS st,
             least(c.fs, c.fsim, c.fr) AS res, least(c.fs, c.fsim) AS buy
      FROM ct c CROSS JOIN t)
SELECT hours,
       COUNT(*) FILTER (WHERE res IS NULL OR res >= st) AS pending,
       ROUND(100.0 * COUNT(*) FILTER (WHERE (res IS NULL OR res >= st) AND buy < st + INTERVAL 7 DAY)
                   / COUNT(*) FILTER (WHERE res IS NULL OR res >= st), 2) AS waste_pct
FROM x GROUP BY hours ORDER BY hours
""")
rows = []
for h in (1, 4, 12, 24, 48):
    episodes(h)
    rows.append(con.execute(f"""
    WITH a AS (
        SELECT e.user_id, e.ep,
               COUNT(*) FILTER (WHERE least(p.fs, p.fsim, p.fr) IS NULL OR least(p.fs, p.fsim, p.fr) >= e.send_time) AS n,
               COUNT(*) FILTER (WHERE (least(p.fs, p.fsim, p.fr) IS NULL OR least(p.fs, p.fsim, p.fr) >= e.send_time)
                                  AND least(p.fs, p.fsim) < e.send_time + INTERVAL 7 DAY)                       AS b
        FROM eps e JOIN pt p ON p.user_id = e.user_id AND p.cart_time >= e.ep_start AND p.cart_time <= e.ep_end
        WHERE e.send_time < TIMESTAMP '2020-02-23'
        GROUP BY 1, 2)
    SELECT {h} AS hours, COUNT(*) AS alerts,
           ROUND(100.0 * COUNT(*) FILTER (WHERE b > 0) / COUNT(*), 2) AS strict_pct,
           ROUND(100.0 * COUNT(*) FILTER (WHERE b = n) / COUNT(*), 2) AS lenient_pct,
           ROUND(100 * AVG(b::DOUBLE / n), 2) AS mid_pct
    FROM a WHERE n > 0""").fetchone())
print(f"\n## 10-2. 결론 ① 알림 단위(D3) 모든 T  ({time.time() - t0:.0f}초)")
print(" hours  alerts  strict_pct  lenient_pct  mid_pct")
for r in rows:
    print(f"{r[0]:>6} {r[1]:>7} {r[2]:>11} {r[3]:>12} {r[4]:>8}")

# ---------------------------------------------------------------------
# 11. V3-7: 알림 단위 '돌아옴' 확인용 정의로 결론 ④ 다시 보기
#   확인용 돌아옴: 구간 마지막 담기 1시간 뒤부터 발송 전에 시작된 접속이 있음(접속이 같은지는 안 봄)
#   비교용으로 주 정의(sql/16 16-7)도 같이 계산한다
# ---------------------------------------------------------------------
episodes(48)
q("11. V3-7 결론 ④, 돌아옴 주 정의 vs 확인용 정의", """
WITH a AS (
    SELECT e.user_id, e.ep, e.ep_start, e.ep_end, e.send_time, e.last_session,
           COUNT(*) FILTER (WHERE least(p.fs, p.fsim, p.fr) IS NULL OR least(p.fs, p.fsim, p.fr) >= e.send_time) AS n,
           COUNT(*) FILTER (WHERE (least(p.fs, p.fsim, p.fr) IS NULL OR least(p.fs, p.fsim, p.fr) >= e.send_time)
                              AND least(p.fs, p.fsim) < e.send_time + INTERVAL 7 DAY)                       AS b
    FROM eps e JOIN pt p ON p.user_id = e.user_id AND p.cart_time >= e.ep_start AND p.cart_time <= e.ep_end
    WHERE e.send_time < TIMESTAMP '2020-02-23' AND e.ep_start >= TIMESTAMP '2019-11-01'
    GROUP BY 1, 2, 3, 4, 5, 6),
s AS (
    SELECT a.*,
           EXISTS (SELECT 1 FROM sess x WHERE x.user_id = a.user_id AND x.s0 > a.ep_end
                     AND x.s0 < a.send_time AND x.user_session <> a.last_session)          AS ret_main,
           EXISTS (SELECT 1 FROM sess x WHERE x.user_id = a.user_id
                     AND x.s0 >= a.ep_end + INTERVAL 1 HOUR AND x.s0 < a.send_time)        AS ret_alt,
           EXISTS (SELECT 1 FROM buys x WHERE x.user_id = a.user_id
                     AND x.event_time >= a.ep_start - INTERVAL 30 DAY AND x.event_time < a.ep_start) AS bought_before
    FROM a WHERE n > 0),
g AS (
    SELECT '1_주 정의' AS def, (ret_main OR bought_before) AS sig, b FROM s
    UNION ALL
    SELECT '2_확인용 정의', (ret_alt OR bought_before), b FROM s)
SELECT def,
       COUNT(*) FILTER (WHERE sig)                                                     AS sig_alerts,
       ROUND(100.0 * COUNT(*) FILTER (WHERE sig AND b > 0) / COUNT(*) FILTER (WHERE sig), 2)         AS sig_strict,
       COUNT(*) FILTER (WHERE NOT sig)                                                 AS nosig_alerts,
       ROUND(100.0 * COUNT(*) FILTER (WHERE NOT sig AND b > 0) / COUNT(*) FILTER (WHERE NOT sig), 2) AS nosig_strict,
       ROUND((1.0 * COUNT(*) FILTER (WHERE sig AND b > 0) / COUNT(*) FILTER (WHERE sig))
           / (1.0 * COUNT(*) FILTER (WHERE NOT sig AND b > 0) / COUNT(*) FILTER (WHERE NOT sig)), 3) AS ratio
FROM g GROUP BY def ORDER BY def
""")
print(f"\n끝 ({time.time() - t0:.0f}초)")

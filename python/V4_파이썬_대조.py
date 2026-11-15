# =====================================================================
# 검증 V4: SQL 결과를 Python(DuckDB)으로 처음부터 다시 계산           (6단계 검증, 정의서 9-2 V4)
# 왜: 같은 사람이 같은 도구로 짠 쿼리는 같은 실수를 반복할 수 있다.
#     원본 CSV 5개를 PostgreSQL과 작업 테이블을 거치지 않고 다시 읽어, 정의서의 정의만 보고 계산한다.
#     결과가 SQL과 같으면, 적재·작업 테이블·쿼리 어디에도 숫자를 바꾸는 실수가 없다는 뜻이다.
# 실행: 프로젝트 폴더에서 python python/V4_파이썬_대조.py  (duckdb 필요, 원본 CSV는 data/raw)
#       시각은 원본 그대로 UTC로 읽는다.
# 결과(2026-11-09, 약 20초): 모두 SQL과 같음
#   1. 행 수 10월 4,102,283 / 11월 4,635,837 / 12월 3,533,286 / 1월 4,264,752 / 2월 4,156,682, 합계 20,692,840
#      12월 조회 1,728,331 · 담기 927,124 · 빼기 664,655 · 구매 213,176
#   2. M1 4,269,263쌍 / 1시간 556,034 / 하루 808,028 / 7일 967,898
#   3. D1 48시간 대기 쌍 2,106,808, 낭비 157,683 (7.48%)
#   4. H6 다시 봄 83,782 (15.24%) / 돌아왔지만 안 봄 716,595 (11.04%) / 안 돌아옴 1,304,968 (5.04%)
#   5. 48시간 알림 단순 533,792 → 우리 435,772 (감소 18.36%), 엄격 5.57% / 느슨 3.21%
# =====================================================================
import sys, time
import duckdb

RAW = sys.argv[1] if len(sys.argv) > 1 else "data/raw"
FILES = ["2019-Oct", "2019-Nov", "2019-Dec", "2020-Jan", "2020-Feb"]
con = duckdb.connect()
con.execute("SET threads = 2")
con.execute("SET preserve_insertion_order = true")  # rowid가 원본 줄 순서를 따르게
t0 = time.time()

def q(title, sql):
    print(f"\n## {title}  ({time.time() - t0:.0f}초)")
    print(con.execute(sql).fetchdf().to_string(index=False))

# 원본 읽기: 열 이름과 형식을 원본 CSV 머리줄 그대로 고정한다.
parts = []
for f in FILES:
    parts.append(f"""
    SELECT '{f}' AS source_file,
           strptime(replace(event_time, ' UTC', ''), '%Y-%m-%d %H:%M:%S') AS event_time,
           event_type, product_id, category_id, category_code, brand, price, user_id, user_session
    FROM read_csv('{RAW}/{f}.csv', header = true, all_varchar = false,
                  columns = {{'event_time':'VARCHAR','event_type':'VARCHAR','product_id':'BIGINT',
                             'category_id':'BIGINT','category_code':'VARCHAR','brand':'VARCHAR',
                             'price':'DOUBLE','user_id':'BIGINT','user_session':'VARCHAR'}})""")
con.execute("CREATE TABLE ev AS " + " UNION ALL ".join(parts))

# ---------------------------------------------------------------------
# 1. 총 행 수와 파일·행동별 행 수 (sql/01, sql/02)
# ---------------------------------------------------------------------
q("1. 파일별 행 수", "SELECT source_file, COUNT(*) AS n FROM ev GROUP BY 1 ORDER BY MIN(event_time)")
q("1. 전체 행 수", "SELECT COUNT(*) AS total_rows FROM ev")
q("1. 12월 행동별 행 수", "SELECT event_type, COUNT(*) AS n FROM ev WHERE source_file = '2019-Dec' GROUP BY 1 ORDER BY 1")

# 공통 재료
con.execute("CREATE TABLE buys AS SELECT user_id, product_id, category_id, event_time FROM ev WHERE event_type = 'purchase'")
con.execute("CREATE TABLE rems AS SELECT user_id, product_id, event_time FROM ev WHERE event_type = 'remove_from_cart'")
# 처음 담기: 손님 × 상품마다 가장 이른 담기. 카테고리는 두 가지로 둔다.
#   cat_min  : 그 쌍의 담기 기록 중 가장 작은 카테고리 번호 (sql/03 cart_pairs, D1·M1)
#   cat_first: 처음 담은 기록의 카테고리 번호 (sql/08 cart_first, H6·D3)
#   처음 담은 기록 = 가장 이른 시각, 같은 시각이면 원본 파일에서 먼저 나온 줄(sql/08의 row_id 순서와 같음).
#   그 줄의 접속이 비어 있으면 비어 있는 채로 둔다(arg_min_null). arg_min은 빈 값을 건너뛰고
#   다음 줄의 접속을 가져와서, 처음 한 번 돌렸을 때 H6 대상이 64쌍 많게 나왔다.
con.execute("""
CREATE TABLE pairs AS
SELECT user_id, product_id,
       MIN(event_time)                         AS cart_time,
       MIN(category_id)                        AS cat_min,
       arg_min_null(category_id, (event_time, rowid))  AS cat_first,
       arg_min_null(user_session, (event_time, rowid)) AS cart_session
FROM ev WHERE event_type = 'cart'
GROUP BY user_id, product_id
""")

# ---------------------------------------------------------------------
# 2. M1: 처음 담은 뒤 1시간·하루·7일 안에 그 상품을 샀나 (sql/04)
# ---------------------------------------------------------------------
q("2. M1", """
WITH b AS (
    SELECT p.user_id, p.product_id, p.cart_time,
           MIN(x.event_time) AS buy_time
    FROM pairs p
    LEFT JOIN buys x ON x.user_id = p.user_id AND x.product_id = p.product_id AND x.event_time >= p.cart_time
    WHERE p.cart_time < TIMESTAMP '2020-02-23'
    GROUP BY 1, 2, 3
)
SELECT COUNT(*) AS pairs,
       COUNT(*) FILTER (WHERE buy_time < cart_time + INTERVAL 1 HOUR) AS h1,
       COUNT(*) FILTER (WHERE buy_time < cart_time + INTERVAL 1 DAY)  AS d1,
       COUNT(*) FILTER (WHERE buy_time < cart_time + INTERVAL 7 DAY)  AS d7
FROM b
""")

# ---------------------------------------------------------------------
# 3. D1 48시간 (sql/07)
#   대상: 2020-02-20 전에 처음 담은 쌍
#   대기 쌍: 발송(담은 뒤 48시간) 때까지 그 상품을 안 샀고, 같은 카테고리 다른 상품도 안 샀고, 빼지도 않은 쌍
#   낭비: 대기 쌍 중 발송 뒤 7일 안에 그 상품이나 같은 카테고리 다른 상품을 산 쌍
# ---------------------------------------------------------------------
def first_times(table, cat_col, days):
    con.execute(f"""
    CREATE TABLE {table} AS
    WITH s AS (
        SELECT p.user_id, p.product_id, MIN(x.event_time) AS t
        FROM pairs p JOIN buys x
          ON x.user_id = p.user_id AND x.product_id = p.product_id
         AND x.event_time >= p.cart_time AND x.event_time < p.cart_time + INTERVAL {days} DAY
        GROUP BY 1, 2),
    c AS (
        SELECT p.user_id, p.product_id, MIN(x.event_time) AS t
        FROM pairs p JOIN buys x
          ON x.user_id = p.user_id AND x.category_id = p.{cat_col} AND x.product_id <> p.product_id
         AND x.event_time >= p.cart_time AND x.event_time < p.cart_time + INTERVAL {days} DAY
        GROUP BY 1, 2),
    r AS (
        SELECT p.user_id, p.product_id, MIN(x.event_time) AS t
        FROM pairs p JOIN rems x
          ON x.user_id = p.user_id AND x.product_id = p.product_id
         AND x.event_time >= p.cart_time AND x.event_time < p.cart_time + INTERVAL {days} DAY
        GROUP BY 1, 2)
    SELECT p.*, s.t AS first_same, c.t AS first_similar, r.t AS first_remove
    FROM pairs p
    LEFT JOIN s USING (user_id, product_id)
    LEFT JOIN c USING (user_id, product_id)
    LEFT JOIN r USING (user_id, product_id)
    """)

first_times("ct", "cat_min", 10)      # D1·H6용(담은 뒤 10일까지)
q("3. D1 48시간", """
WITH x AS (
    SELECT *, cart_time + INTERVAL 48 HOUR AS send_time,
           least(first_same, first_similar, first_remove) AS resolved,
           least(first_same, first_similar)               AS bought
    FROM ct WHERE cart_time < TIMESTAMP '2020-02-20')
SELECT COUNT(*) FILTER (WHERE resolved IS NULL OR resolved >= send_time) AS pending,
       COUNT(*) FILTER (WHERE (resolved IS NULL OR resolved >= send_time)
                          AND bought < send_time + INTERVAL 7 DAY)       AS wasted,
       ROUND(100.0 * wasted / pending, 2)                                AS waste_pct
FROM x
""")

# ---------------------------------------------------------------------
# 4. H6 주 정의 (sql/09)
#   대상: D1의 48시간 대기 쌍 중 처음 담은 접속이 있는 쌍
#   돌아옴: 담은 뒤 48시간 안에, 처음 담은 접속과 다른 접속을 새로 시작했다(접속 시작 = 그 접속의 첫 기록)
#   다시 봄: 담은 뒤 48시간 안에, 처음 담은 접속이 아닌 접속에서 그 상품을 조회했다
#   A 다시 봄 / B 돌아왔지만 안 봄 / C 안 돌아옴
# ---------------------------------------------------------------------
con.execute("CREATE TABLE sess AS SELECT user_id, user_session, MIN(event_time) AS s0 FROM ev WHERE user_session IS NOT NULL GROUP BY 1, 2")
con.execute("CREATE TABLE views AS SELECT user_id, product_id, user_session, event_time FROM ev WHERE event_type = 'view'")
q("4. H6 주 정의", """
WITH base AS (
    SELECT c.*, c.cart_time + INTERVAL 48 HOUR AS send_time,
           least(first_same, first_similar) < c.cart_time + INTERVAL 48 HOUR + INTERVAL 7 DAY AS wasted
    FROM ct c
    WHERE c.cart_time < TIMESTAMP '2020-02-20'
      AND (least(first_same, first_similar, first_remove) IS NULL
           OR least(first_same, first_similar, first_remove) >= c.cart_time + INTERVAL 48 HOUR)
      AND c.cart_session IS NOT NULL),
ret AS (
    SELECT DISTINCT b.user_id, b.product_id
    FROM base b JOIN sess s
      ON s.user_id = b.user_id AND s.s0 > b.cart_time AND s.s0 < b.send_time
     AND s.user_session <> b.cart_session),
rev AS (
    SELECT DISTINCT b.user_id, b.product_id
    FROM base b JOIN views v
      ON v.user_id = b.user_id AND v.product_id = b.product_id
     AND v.event_time > b.cart_time AND v.event_time < b.send_time
     AND v.user_session <> b.cart_session),
g AS (
    SELECT b.*,
           CASE WHEN rev.user_id IS NOT NULL THEN 'A_다시 봄'
                WHEN ret.user_id IS NOT NULL THEN 'B_돌아왔지만 안 봄'
                ELSE 'C_안 돌아옴' END AS grp
    FROM base b
    LEFT JOIN rev USING (user_id, product_id)
    LEFT JOIN ret USING (user_id, product_id))
SELECT grp, COUNT(*) AS pending,
       ROUND(100.0 * COUNT(*) FILTER (WHERE wasted) / COUNT(*), 2) AS waste_pct
FROM g GROUP BY grp ORDER BY grp
""")

# ---------------------------------------------------------------------
# 5. (추가) D2·D3 48시간 알림 (sql/16, sql/18)
#   알림 구간: 손님의 담기 기록(다시 담기 포함)을 시간순으로 놓고, 바로 앞 담기와 48시간 이상 떨어지면 새 구간
#   발송: 구간의 마지막 담기 + 48시간. 발송이 2020-02-23 전인 구간만
#   묶음: 구간 안에서 처음 담은 상품(처음 담기 시각이 구간 안). 상품의 결론 시각은 담은 뒤 30일까지 본다
#   단순 규칙: 그 상품을 아직 안 산 상품이 하나라도 있으면 보냄
#   우리 규칙: 안 샀고, 같은 카테고리 다른 상품도 안 샀고, 빼지도 않은 상품이 하나라도 있으면 보냄
#   엄격: 남은 상품 중 하나라도 발송 뒤 7일 안에 산 알림 / 느슨: 남은 상품을 전부 산 알림
# ---------------------------------------------------------------------
con.execute("DROP TABLE ct")
first_times("pt", "cat_first", 30)
q("5. D2·D3 48시간 알림", """
WITH c AS (
    -- 같은 초의 담기는 원본 줄 순서(rowid)로 줄 세운다(간격을 재는 순서 = 구간 번호를 매기는 순서)
    SELECT user_id, event_time, rowid AS rid,
           event_time - lag(event_time) OVER (PARTITION BY user_id ORDER BY event_time, rowid) AS gap
    FROM ev WHERE event_type = 'cart'),
e AS (
    SELECT user_id, event_time,
           SUM(CASE WHEN gap IS NULL OR gap >= INTERVAL 48 HOUR THEN 1 ELSE 0 END)
               OVER (PARTITION BY user_id ORDER BY event_time, rid ROWS UNBOUNDED PRECEDING) AS ep
    FROM c),
eps AS (
    SELECT user_id, ep, MIN(event_time) AS ep_start, MAX(event_time) AS ep_end,
           MAX(event_time) + INTERVAL 48 HOUR AS send_time
    FROM e GROUP BY 1, 2),
it AS (
    SELECT e.user_id, e.ep, e.send_time,
           (p.first_same IS NULL OR p.first_same >= e.send_time) AS simple_left,
           (least(p.first_same, p.first_similar, p.first_remove) IS NULL
            OR least(p.first_same, p.first_similar, p.first_remove) >= e.send_time) AS rule_left,
           coalesce(least(p.first_same, p.first_similar) < e.send_time + INTERVAL 7 DAY, false) AS bought
    FROM eps e JOIN pt p
      ON p.user_id = e.user_id AND p.cart_time >= e.ep_start AND p.cart_time <= e.ep_end
    WHERE e.send_time < TIMESTAMP '2020-02-23'),
a AS (
    SELECT user_id, ep,
           COUNT(*) FILTER (WHERE simple_left)            AS n_simple,
           COUNT(*) FILTER (WHERE rule_left)              AS n_rule,
           COUNT(*) FILTER (WHERE rule_left AND bought)   AS n_bought
    FROM it GROUP BY 1, 2)
SELECT COUNT(*) FILTER (WHERE n_simple > 0)                                        AS simple_alerts,
       COUNT(*) FILTER (WHERE n_rule > 0)                                          AS rule_alerts,
       ROUND(100.0 * (1 - rule_alerts / simple_alerts), 2)                         AS reduction_pct,
       ROUND(100.0 * COUNT(*) FILTER (WHERE n_rule > 0 AND n_bought > 0) / rule_alerts, 2)        AS strict_pct,
       ROUND(100.0 * COUNT(*) FILTER (WHERE n_rule > 0 AND n_bought = n_rule) / rule_alerts, 2)   AS lenient_pct
FROM a
""")
print(f"\n끝 ({time.time() - t0:.0f}초)")

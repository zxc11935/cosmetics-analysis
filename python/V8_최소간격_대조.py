# =====================================================================
# 검증 V4 확장: 최소 간격 규칙(sql/17)과 V8 (a)·(b)·(c)(sql/31)를 원본 CSV에서 다시 계산해 SQL과 대조
# 왜: 결론 문장의 "늦게 보내는 대가(3.4%)"와 10-1의 "늦게 받음·놓침" 숫자는 SQL로만 계산했다.
#     특히 sql/17의 최소 간격 규칙은 재귀 쿼리라 실수가 숨기 쉬워, 같은 규칙을 Python 반복문으로 따로 짜서 맞춰 본다.
# 규칙(sql/17 17-2와 같음): 사람마다 구간을 순서대로 따라간다.
#   - 다음 구간이 지금 묶음의 발송 예정 시각(cand) 전에 시작하면 같은 묶음에 합친다.
#     cand = max(그 구간의 원래 발송 시각, 마지막으로 실제 보낸 시각 + M)
#   - 아니면 새 묶음. 지금 묶음에 남은 상품이 있었으면(상품이 있고, 가장 늦게 끝나는 상품이 cand까지 안 끝남) cand에 보낸 것으로 친다.
#     새 묶음의 cand = max(원래 발송 시각, 마지막으로 실제 보낸 시각 + M)
# 실행: 프로젝트 폴더에서 python python/V8_최소간격_대조.py  (duckdb, pandas 필요, 원본 CSV는 data/raw)
# 결과: 맨 아래 "결과 기록"에 적는다
# =====================================================================
import sys, time
import duckdb
import numpy as np
import pandas as pd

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
    f"event_type, product_id, category_id, user_id "
    f"FROM read_csv('{RAW}/{f}.csv', header = true, columns = {COLS})" for f in FILES))
con.execute("CREATE TABLE buys AS SELECT user_id, product_id, category_id, event_time FROM ev WHERE event_type = 'purchase'")
con.execute("CREATE TABLE rems AS SELECT user_id, product_id, event_time FROM ev WHERE event_type = 'remove_from_cart'")
con.execute("CREATE TABLE carts AS SELECT user_id, event_time, rowid AS rid FROM ev WHERE event_type = 'cart'")
con.execute("""CREATE TABLE pairs AS SELECT user_id, product_id, MIN(event_time) AS cart_time, MIN(category_id) AS cat_min,
               arg_min_null(category_id, (event_time, rowid)) AS cat_first FROM ev WHERE event_type = 'cart' GROUP BY 1, 2""")
con.execute("DROP TABLE ev")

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
    SELECT p.user_id, p.product_id, p.cart_time, s.t AS fs, c.t AS fsim, r.t AS fr
    FROM pairs p LEFT JOIN s USING (user_id, product_id) LEFT JOIN c USING (user_id, product_id)
                 LEFT JOIN r USING (user_id, product_id)""")

first_times("ct", "cat_min", 10)    # cart_times (V8 a)
first_times("pt", "cat_first", 30)  # pair_times (sql/17, V8 b)

# ---------------------------------------------------------------------
# V8 (a) 31-1: 1시간에 '알림 없이는 안 살 쌍' 중 T 전에 빼고 떠난 쌍과 칸만 옮긴 쌍
# ---------------------------------------------------------------------
print("## 31-1 T 1시간안살쌍 ①빼고떠남 ②칸만옮김 T에안살쌍 ①중빼기")
for r in con.execute("""
WITH b AS (SELECT *, least(fs, fsim) AS buy, least(fs, fsim, fr) AS res FROM ct
           WHERE cart_time < TIMESTAMP '2020-02-20'
             AND (least(fs, fsim, fr) IS NULL OR least(fs, fsim, fr) >= cart_time + INTERVAL 1 HOUR)
             AND NOT coalesce(least(fs, fsim) < cart_time + INTERVAL 1 HOUR + INTERVAL 7 DAY, false))
SELECT t.h, COUNT(*),
       COUNT(*) FILTER (WHERE res < cart_time + to_hours(t.h)),
       COUNT(*) FILTER (WHERE (res IS NULL OR res >= cart_time + to_hours(t.h)) AND buy < cart_time + to_hours(t.h) + INTERVAL 7 DAY),
       COUNT(*) FILTER (WHERE (res IS NULL OR res >= cart_time + to_hours(t.h))
                          AND NOT coalesce(buy < cart_time + to_hours(t.h) + INTERVAL 7 DAY, false)),
       COUNT(*) FILTER (WHERE res < cart_time + to_hours(t.h) AND res = fr)
FROM b CROSS JOIN (SELECT unnest([4, 24, 48]) AS h) t GROUP BY t.h ORDER BY t.h""").fetchall():
    print(f"{r[0]}  {r[1]:,}  {r[2]:,} ({100 * r[2] / r[1]:.4f}%)  {r[3]:,}  {r[4]:,}  {r[5]:,}")

# ---------------------------------------------------------------------
# V8 (c) 31-3: 담은 기록이 없거나 처음 담기 전에 뺀 빼기((손님, 상품, 시각)이 같은 줄은 하나로)
# ---------------------------------------------------------------------
print("\n## 31-3 기간 빼기 한번도안담음 첫담기전에뺌 비율")
for r in con.execute("""
WITH r AS (SELECT DISTINCT user_id, product_id, event_time FROM rems)
SELECT CASE WHEN r.event_time < TIMESTAMP '2019-10-08' THEN '2019-10 첫주' ELSE strftime(r.event_time, '%Y-%m') END AS period,
       COUNT(*), COUNT(*) FILTER (WHERE p.cart_time IS NULL), COUNT(*) FILTER (WHERE p.cart_time > r.event_time),
       100.0 * COUNT(*) FILTER (WHERE p.cart_time IS NULL OR p.cart_time > r.event_time) / COUNT(*)
FROM r LEFT JOIN pairs p USING (user_id, product_id) GROUP BY 1 ORDER BY 1""").fetchall():
    print(f"{r[0]}  {r[1]:,}  {r[2]:,}  {r[3]:,}  {r[4]:.4f}")

# ---------------------------------------------------------------------
# 최소 간격 규칙 따라가기(sql/17 17-2)
# ---------------------------------------------------------------------
INF = np.int64(2 ** 62)          # PostgreSQL 'infinity' 대신
CUT = int(pd.Timestamp('2020-02-23').timestamp())
sim_rows, grp_rows = [], []
for T in (1, 4, 12):
    con.execute("DROP TABLE IF EXISTS eps")
    con.execute(f"""
    CREATE TABLE eps AS
    WITH c AS (SELECT user_id, event_time, rid,
                      event_time - lag(event_time) OVER (PARTITION BY user_id ORDER BY event_time, rid) AS gap FROM carts),
         e AS (SELECT *, SUM(CASE WHEN gap IS NULL OR gap >= INTERVAL {T} HOUR THEN 1 ELSE 0 END)
                           OVER (PARTITION BY user_id ORDER BY event_time, rid ROWS UNBOUNDED PRECEDING) AS ep FROM c)
    SELECT user_id, ep AS k, MIN(event_time) AS ep_start, MAX(event_time) AS ep_end, MAX(event_time) + INTERVAL {T} HOUR AS due
    FROM e GROUP BY 1, 2""")
    con.execute(f"DROP TABLE IF EXISTS eps{T}")
    con.execute(f"""
    CREATE TABLE eps{T} AS
    SELECT e.user_id, e.k, e.ep_start, e.ep_end, e.due,
           COUNT(p.product_id) AS new_items,
           MAX(CASE WHEN p.product_id IS NULL THEN NULL           -- 새 상품이 없는 구간은 빈 값(sql/17과 같음)
                    ELSE coalesce(epoch(least(p.fs, p.fsim, p.fr))::BIGINT, {int(INF)}) END) AS max_resolve
    FROM eps e LEFT JOIN pt p ON p.user_id = e.user_id AND p.cart_time >= e.ep_start AND p.cart_time <= e.ep_end
    GROUP BY 1, 2, 3, 4, 5""")
    d = con.execute(f"""SELECT user_id, k, epoch(ep_start)::BIGINT, epoch(due)::BIGINT, new_items, max_resolve
                        FROM eps{T} ORDER BY user_id, k""").fetchnumpy()
    uid, kk, st, due, items, mres = (d[c] for c in d)
    mres_null = np.ma.getmaskarray(mres) if np.ma.isMaskedArray(mres) else np.zeros(len(uid), bool)
    mres = np.asarray(np.ma.filled(mres, 0) if np.ma.isMaskedArray(mres) else mres, dtype=np.int64)
    n = len(uid)
    L_uid, L_st, L_due, L_items, L_mres, L_null = uid.tolist(), st.tolist(), due.tolist(), items.tolist(), mres.tolist(), mres_null.tolist()
    for M in (12, 24, 48):
        mh = M * 3600
        gid = np.empty(n, np.int64)
        g_user, g_cand, g_items, g_res = [], [], [], []
        prev_user = None
        g = -1
        for i in range(n):
            u = L_uid[i]
            r_i = None if L_null[i] else L_mres[i]
            if u != prev_user:                      # 첫 구간
                prev_user = u
                last_send = None
                g += 1
                cand = L_due[i]; gres = r_i; gitems = L_items[i]
                g_user.append(u); g_cand.append(cand); g_items.append(gitems); g_res.append(gres)
            elif L_st[i] < cand:                      # 같은 묶음에 합침
                cand = max(L_due[i], last_send + mh) if last_send is not None else L_due[i]
                gres = r_i if gres is None else (gres if r_i is None else max(gres, r_i))
                gitems += L_items[i]
                g_cand[g] = cand; g_items[g] = gitems; g_res[g] = gres
            else:                                   # 새 묶음
                if gitems > 0 and gres is not None and gres >= cand:
                    last_send = cand
                cand = max(L_due[i], last_send + mh) if last_send is not None else L_due[i]
                g += 1
                gres = r_i; gitems = L_items[i]
                g_user.append(u); g_cand.append(cand); g_items.append(gitems); g_res.append(gres)
            gid[i] = g
        G = len(g_user)
        gres_arr = np.array([INF if x is None else x for x in g_res], dtype=np.int64)
        gres_null = np.array([x is None for x in g_res])
        g_cand_arr = np.array(g_cand, dtype=np.int64)
        g_items_arr = np.array(g_items, dtype=np.int64)
        sent = (g_items_arr > 0) & (~gres_null) & (gres_arr >= g_cand_arr) & (g_cand_arr < CUT)
        grp_rows.append(pd.DataFrame({"T": T, "M": M, "g": np.arange(G), "user_id": np.array(g_user, dtype=np.int64),
                                      "cand": g_cand_arr, "items": g_items_arr, "sent": sent}))
        sim_rows.append(pd.DataFrame({"T": T, "M": M, "user_id": uid, "k": kk, "g": gid, "due": due,
                                      "ep_items": np.asarray(items, dtype=np.int64)}))
        print(f"따라가기 T={T} M={M}: 구간 {n:,}, 묶음 {G:,} ({time.time() - t0:.0f}초)", flush=True)

grp = pd.concat(grp_rows, ignore_index=True)
sim = pd.concat(sim_rows, ignore_index=True)
con.register("grp_df", grp); con.register("sim_df", sim)
con.execute("CREATE TABLE grp AS SELECT * FROM grp_df")
con.execute("CREATE TABLE sim AS SELECT s.*, g.cand, g.sent FROM sim_df s JOIN grp g USING (T, M, g)")

print("\n## 17-3 T M 알림 받는사람 스팸우려% 일주일최대 늦게간상품% 평균지연(시간)")
for r in con.execute("""
WITH s AS (SELECT * FROM grp WHERE sent),
n7 AS (SELECT T, M, user_id, COUNT(*) OVER (PARTITION BY T, M, user_id ORDER BY cand
                                          RANGE BETWEEN CURRENT ROW AND 604800 FOLLOWING) AS n7 FROM s),
f AS (SELECT T, M, COUNT(*) AS alerts, COUNT(DISTINCT user_id) AS people,
             100.0 * COUNT(DISTINCT user_id) FILTER (WHERE n7 > 3) / COUNT(DISTINCT user_id) AS over3, MAX(n7) AS mx
      FROM n7 GROUP BY 1, 2),
d AS (SELECT T, M, SUM(ep_items) AS items, SUM(ep_items) FILTER (WHERE cand > due) AS dl,
             SUM(ep_items * (cand - due) / 3600.0) FILTER (WHERE cand > due) AS dh
      FROM sim WHERE sent GROUP BY 1, 2)
SELECT f.T, f.M, f.alerts, f.people, f.over3, f.mx, 100.0 * coalesce(d.dl, 0) / d.items, d.dh / d.dl
FROM f JOIN d USING (T, M) ORDER BY 1, 2""").fetchall():
    print(f"{r[0]}  {r[1]}  {r[2]:,}  {r[3]:,}  {r[4]:.4f}  {r[5]}  {r[6]:.4f}  " + ("-" if r[7] is None else f"{r[7]:.4f}"))

print("\n## 31-2 T M 남은상품 늦게감% 늦게받음% 놓침% 평균지연(시간)")
con.execute("CREATE TABLE epall AS " + " UNION ALL ".join(f"SELECT {T} AS T, user_id, k, ep_start, ep_end FROM eps{T}" for T in (1, 4, 12)))
for r in con.execute(f"""
WITH x AS (SELECT * FROM sim WHERE cand < {CUT} AND ep_items > 0),
it AS (SELECT x.T, x.M, x.due, x.cand, coalesce(epoch(least(p.fs, p.fsim, p.fr))::BIGINT, NULL) AS res
       FROM x JOIN epall e ON e.T = x.T AND e.user_id = x.user_id AND e.k = x.k
              JOIN pt p ON p.user_id = e.user_id AND p.cart_time >= e.ep_start AND p.cart_time <= e.ep_end)
SELECT T, M, COUNT(*) FILTER (WHERE res IS NULL OR res >= due) AS n,
       100.0 * COUNT(*) FILTER (WHERE (res IS NULL OR res >= due) AND cand > due) / n,
       100.0 * COUNT(*) FILTER (WHERE (res IS NULL OR res >= cand) AND cand > due) / n,
       100.0 * COUNT(*) FILTER (WHERE res >= due AND res < cand AND cand > due) / n,
       AVG((cand - due) / 3600.0) FILTER (WHERE (res IS NULL OR res >= cand) AND cand > due)
FROM it GROUP BY 1, 2 ORDER BY 1, 2""").fetchall():
    print(f"{r[0]}  {r[1]}  {r[2]:,}  {r[3]:.4f}  {r[4]:.4f}  {r[5]:.4f}  " + ("-" if r[6] is None else f"{r[6]:.4f}"))
print(f"\n끝 ({time.time() - t0:.0f}초)")

# ---------------------------------------------------------------------
# 결과 기록
# ---------------------------------------------------------------------
# 실행: 2026-11-10, 약 30초
#   31-1: 1시간 안 살 쌍 2,270,716. T=4 88,596(3.9%) / 3,479 / 2,178,641, T=24 217,482(9.6%) / 15,584 / 2,037,650,
#         T=48 293,914(12.9%) / 27,677 / 1,949,125. ①은 모두 빼기 → sql/31과 같음
#   31-3: 10월 첫 주 37.77%, 10월 나머지 20.83%, 11월 12.79%, 12월 9.99%, 1월 9.47%, 2월 8.38% → 같음
#   17-3: 아홉 조합의 알림 수, 받는 사람, 스팸 우려, 일주일 최대, 늦게 간 상품, 평균 지연이 sql/17과 모두 같음
#         (예: 1·48 560,168통, 1.36%, 4통, 20.66%, 27.9시간)
#   31-2: 아홉 조합 모두 sql/31과 같음(예: 4·48 2,563,376개, 16.27 / 13.16 / 3.12%, 22.9시간)
#   17-3과 31-2의 늦게 간 비율 차이 최대 1·48: 22.1864 − 20.6640 = 1.5224%p

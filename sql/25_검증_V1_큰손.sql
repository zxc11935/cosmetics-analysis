-- =====================================================================
-- 25. 검증 V1: 큰손을 빼거나 손님 한 명을 한 표로 쳐도 결론이 버티나   (6단계 검증)
-- 왜: 쌍 단위 계산은 담기 쌍을 많이 만든 손님에게 그만큼 큰 비중을 준다.
--     소수의 큰손이 결론을 끌고 갔는지 보려고. 통과 기준은 결과 전에 정의서 9-2에 적었다.
-- 큰손: 5개월 동안 담은 쌍 수(cart_first) 기준 상위 0.1% / 1% / 5% 손님
-- 실행일: 2026-11-09
-- =====================================================================


-- ---------------------------------------------------------------------
-- 25-1. 쌍 단위 추천 시점(결론 ①)
-- 왜: D1과 같은 쌍·같은 정의로, 큰손을 뺀 낭비율과 손님 한 표 낭비율을 함께 보려고.
-- 결과(낭비율 %):
--   T    전체   상위0.1%뺌  상위1%뺌  상위5%뺌  손님한표  상위1%의 대기 쌍 비중
--   1    18.86  19.03       18.02     14.80     9.88      20.9
--   3    15.25  15.30       14.14     11.01     7.30      20.8
--   4    14.63  14.67       13.48     10.39     6.89      20.7
--   6    13.86  13.90       12.67     9.66      6.42      20.6
--   10   12.93  12.96       11.73     8.84      5.93      20.4
--   12   12.44  12.46       11.22     8.42      5.70      20.3
--   24   9.85   9.81        8.60      6.09      4.42      19.6
--   48   7.48   7.43        6.36      4.29      3.32      18.6
--   72   6.12   6.06        5.11      3.31      2.71      17.8
--   → 전체 값이 D1과 같음(확인 통과).
--     전체·0.1% 뺌은 48시간, 1%·5% 뺌과 손님 한 표는 24시간 → 흔들림.
--     쌍 단위 48시간은 상위 1% 안팎의 큰손이 끌고 간 결과(7일 기준. 14일로 재면 바뀜, sql/26).
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH u AS (
    SELECT user_id,
           CUME_DIST() OVER (ORDER BY COUNT(*) DESC) AS top_share
    FROM cosmetics.cart_first
    GROUP BY user_id
),
t(hours) AS (
    VALUES (1), (3), (4), (6), (10), (12), (24), (48), (72)
),
x AS (
    SELECT c.user_id, u.top_share, t.hours,
           c.cart_time + make_interval(hours => t.hours)               AS send_time,
           LEAST(c.first_same, c.first_similar)                        AS first_buy,
           LEAST(c.first_same, c.first_similar, c.first_remove)        AS first_resolved
    FROM cosmetics.cart_times c
    JOIN u USING (user_id)
    CROSS JOIN t
),
y AS (
    SELECT hours, user_id, top_share,
           COUNT(*) FILTER (WHERE first_resolved IS NULL OR first_resolved >= send_time) AS pend,
           COUNT(*) FILTER (WHERE (first_resolved IS NULL OR first_resolved >= send_time)
                              AND first_buy < send_time + INTERVAL '7 days')            AS wasted
    FROM x
    GROUP BY hours, user_id, top_share
)
SELECT
    hours,
    ROUND(100.0 * SUM(wasted) / SUM(pend), 2)                                          AS all_pairs,
    ROUND(100.0 * SUM(wasted) FILTER (WHERE top_share > 0.001)
                / SUM(pend)   FILTER (WHERE top_share > 0.001), 2)                     AS ex_top0_1,
    ROUND(100.0 * SUM(wasted) FILTER (WHERE top_share > 0.01)
                / SUM(pend)   FILTER (WHERE top_share > 0.01), 2)                      AS ex_top1,
    ROUND(100.0 * SUM(wasted) FILTER (WHERE top_share > 0.05)
                / SUM(pend)   FILTER (WHERE top_share > 0.05), 2)                      AS ex_top5,
    ROUND(100 * AVG(wasted::numeric / pend) FILTER (WHERE pend > 0), 2)                AS per_person,
    ROUND(100.0 * SUM(pend) FILTER (WHERE top_share <= 0.01) / SUM(pend), 1)           AS top1_share_of_pending
FROM y
GROUP BY hours
ORDER BY hours;


-- ---------------------------------------------------------------------
-- 25-2. 알림 단위 추천 시점과 알아서 산 비율(결론 ①③), 큰손 제외
-- 왜: 큰손을 빼도 알림 단위 24시간이 버티는지, 엄격 기준의 흔들림이 큰손 때문인지 보려고.
-- 결과(%): T  엄격1%뺌 느슨1%뺌 중간1%뺌  엄격5%뺌 느슨5%뺌 중간5%뺌  상위1%의 알림 비중
--   1    14.41  10.53  12.99   11.38  8.66  10.38   10.6
--   4    11.37  7.90   10.10   8.59   6.27  7.74    9.9
--   12   9.27   6.22   8.16    6.85   4.86  6.12    9.0
--   24   6.67   4.30   5.79    4.76   3.28  4.20    7.7
--   48   4.75   2.91   4.05    3.31   2.20  2.89    6.2
--   → 1%·5% 뺌 모두 엄격·느슨·중간값이 24시간을 고름. 상위 1%의 알림 비중은 쌍 비중(약 21%)의 절반 이하.
-- ---------------------------------------------------------------------
WITH u AS (
    SELECT user_id,
           CUME_DIST() OVER (ORDER BY COUNT(*) DESC) AS top_share
    FROM cosmetics.cart_first
    GROUP BY user_id
),
a AS (
    SELECT a.hours, u.top_share,
           a.pending_bought > 0                       AS strict_hit,
           a.pending_bought = a.pending_items         AS lenient_hit,
           a.pending_bought::numeric / a.pending_items AS share
    FROM cosmetics.alerts a
    JOIN u USING (user_id)
    WHERE a.pending_items > 0
)
SELECT
    hours,
    ROUND(100.0 * COUNT(*) FILTER (WHERE strict_hit  AND top_share > 0.01) / COUNT(*) FILTER (WHERE top_share > 0.01), 2) AS strict_ex1,
    ROUND(100.0 * COUNT(*) FILTER (WHERE lenient_hit AND top_share > 0.01) / COUNT(*) FILTER (WHERE top_share > 0.01), 2) AS lenient_ex1,
    ROUND(100 * AVG(share) FILTER (WHERE top_share > 0.01), 2)                                                          AS mid_ex1,
    ROUND(100.0 * COUNT(*) FILTER (WHERE strict_hit  AND top_share > 0.05) / COUNT(*) FILTER (WHERE top_share > 0.05), 2) AS strict_ex5,
    ROUND(100.0 * COUNT(*) FILTER (WHERE lenient_hit AND top_share > 0.05) / COUNT(*) FILTER (WHERE top_share > 0.05), 2) AS lenient_ex5,
    ROUND(100 * AVG(share) FILTER (WHERE top_share > 0.05), 2)                                                          AS mid_ex5,
    ROUND(100.0 * COUNT(*) FILTER (WHERE top_share <= 0.01) / COUNT(*), 1)                                              AS top1_share_of_alerts
FROM a
GROUP BY hours
ORDER BY hours;


-- ---------------------------------------------------------------------
-- 25-3. 알림 감소와 등급 배수(결론 ②④), 큰손 제외
-- 왜: 큰손을 빼도 48시간 알림 감소와 신호 있음/없음 차이가 버티는지 보려고.
-- 결과(개수 → 비율):
--   경우        단순 알림  우리 알림  감소   신호있음(삼)      신호없음(삼)       배수
--   전체        533,792    435,772    18.4%  93,721(9,770)    212,513(9,368)     2.36배
--   상위1% 뺌   499,655    408,781    18.2%  79,766(6,986)    204,955(8,343)     2.15배
--   상위5% 뺌   428,721    354,607    17.3%  57,586(3,512)    184,180(5,757)     1.95배
--   → 감소는 기준(9.2%), 배수는 기준(1.2배) 이상 → 통과.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH u AS (
    SELECT user_id,
           CUME_DIST() OVER (ORDER BY COUNT(*) DESC) AS top_share
    FROM cosmetics.cart_first
    GROUP BY user_id
),
ep AS (
    SELECT e.user_id, e.ep, e.ep_start, e.ep_end, e.send_time, e.last_session,
        COUNT(*) FILTER (WHERE p.first_same IS NULL OR p.first_same >= e.send_time) AS simple_items,
        COUNT(*) FILTER (
            WHERE LEAST(p.first_same, p.first_similar, p.first_remove) IS NULL
               OR LEAST(p.first_same, p.first_similar, p.first_remove) >= e.send_time) AS pend,
        COUNT(*) FILTER (
            WHERE (LEAST(p.first_same, p.first_similar, p.first_remove) IS NULL
                OR LEAST(p.first_same, p.first_similar, p.first_remove) >= e.send_time)
              AND LEAST(p.first_same, p.first_similar) < e.send_time + INTERVAL '7 days') AS bought
    FROM cosmetics.alert_episodes e
    JOIN cosmetics.pair_times p
      ON  p.user_id   = e.user_id
      AND p.cart_time >= e.ep_start
      AND p.cart_time <= e.ep_end
    WHERE e.hours = 48
      AND e.send_time < '2020-02-23 00:00:00+00'
    GROUP BY e.user_id, e.ep, e.ep_start, e.ep_end, e.send_time, e.last_session
),
s AS (
    SELECT ep.*, u.top_share,
           CASE
             WHEN ep.pend = 0 OR ep.ep_start < '2019-11-01 00:00:00+00' THEN NULL
             WHEN EXISTS (SELECT 1 FROM cosmetics.sessions x
                          WHERE x.user_id = ep.user_id
                            AND x.session_start > ep.ep_end
                            AND x.session_start < ep.send_time
                            AND x.user_session <> ep.last_session)
               OR EXISTS (SELECT 1 FROM cosmetics.purchases b
                          WHERE b.user_id = ep.user_id
                            AND b.event_time >= ep.ep_start - INTERVAL '30 days'
                            AND b.event_time <  ep.ep_start)
               THEN true
             ELSE false
           END AS signal
    FROM ep
    JOIN u USING (user_id)
)
SELECT
    cut.label,
    COUNT(*) FILTER (WHERE simple_items > 0)                AS simple_alerts,
    COUNT(*) FILTER (WHERE pend > 0)                        AS rule_alerts,
    COUNT(*) FILTER (WHERE signal)                          AS sig_alerts,
    COUNT(*) FILTER (WHERE signal AND bought > 0)           AS sig_bought,
    COUNT(*) FILTER (WHERE signal = false)                  AS nosig_alerts,
    COUNT(*) FILTER (WHERE signal = false AND bought > 0)   AS nosig_bought
FROM s
JOIN (VALUES ('1_전체', 0.0), ('2_상위1%뺌', 0.01), ('3_상위5%뺌', 0.05)) AS cut(label, lim)
  ON s.top_share > cut.lim
GROUP BY cut.label
ORDER BY cut.label;

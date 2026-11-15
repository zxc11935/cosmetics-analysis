-- =====================================================================
-- 26. 검증 V3-1: '알아서 샀다'를 7일 대신 14일로 보면                (6단계 검증)
-- 왜: 발송 뒤 7일은 임의로 정한 기간이라, 14일로 늘려도 추천 시점(결론 ①)이 같은지 보려고.
--     같은 대상에서 7일과 14일을 나란히 계산한다. 통과 기준은 결과 전에 정의서 9-2에 적었다.
-- 대상 기간: 쌍 단위는 가장 늦은 T(72시간) + 14일 = 17일을 끝까지 보려고 2020-02-13 전에 담은 쌍.
--           알림 단위는 발송 + 14일을 보려고 발송이 2020-02-16 전인 알림.
--           담은 뒤 30일까지 기록한 pair_times를 쓴다(cart_times는 10일까지만 있다).
-- 실행일: 2026-11-09
-- =====================================================================


-- ---------------------------------------------------------------------
-- 26-1. 쌍 단위 (전체 / 상위 1% 뺌 / 손님 한 표)
-- 결과(낭비율 %):
--   T    전체7일 전체14일  1%뺌7일 1%뺌14일  한표7일 한표14일
--   1    18.97   22.12     18.09   20.58     9.90    10.90
--   3    15.34   18.60     14.20   16.80     7.32    8.40
--   4    14.72   17.98     13.53   16.14     6.92    8.00
--   6    13.94   17.21     12.72   15.33     6.44    7.53
--   10   13.01   16.26     11.77   14.37     5.95    7.05
--   12   12.52   15.77     11.27   13.87     5.72    6.82
--   24   9.91    13.06     8.65    11.19     4.45    5.56
--   48   7.52    10.49     6.38    8.75      3.34    4.42
--   72   6.15    8.92      5.13    7.33      2.72    3.77
--   → 고른 T: 전체 48→48, 1% 뺌 24→48, 한 표 24→48.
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
    SELECT p.user_id, u.top_share, t.hours,
           p.cart_time + make_interval(hours => t.hours)               AS send_time,
           LEAST(p.first_same, p.first_similar)                        AS first_buy,
           LEAST(p.first_same, p.first_similar, p.first_remove)        AS first_resolved
    FROM cosmetics.pair_times p
    JOIN u USING (user_id)
    CROSS JOIN t
    WHERE p.cart_time < '2020-02-13 00:00:00+00'
),
y AS (
    SELECT hours, user_id, top_share,
           COUNT(*) FILTER (WHERE first_resolved IS NULL OR first_resolved >= send_time) AS pend,
           COUNT(*) FILTER (WHERE (first_resolved IS NULL OR first_resolved >= send_time)
                              AND first_buy < send_time + INTERVAL '7 days')            AS w7,
           COUNT(*) FILTER (WHERE (first_resolved IS NULL OR first_resolved >= send_time)
                              AND first_buy < send_time + INTERVAL '14 days')           AS w14
    FROM x
    GROUP BY hours, user_id, top_share
)
SELECT
    hours,
    ROUND(100.0 * SUM(w7)  / SUM(pend), 2)                                             AS all_7d,
    ROUND(100.0 * SUM(w14) / SUM(pend), 2)                                             AS all_14d,
    ROUND(100.0 * SUM(w7)  FILTER (WHERE top_share > 0.01) / SUM(pend) FILTER (WHERE top_share > 0.01), 2) AS ex1_7d,
    ROUND(100.0 * SUM(w14) FILTER (WHERE top_share > 0.01) / SUM(pend) FILTER (WHERE top_share > 0.01), 2) AS ex1_14d,
    ROUND(100 * AVG(w7::numeric  / pend) FILTER (WHERE pend > 0), 2)                   AS person_7d,
    ROUND(100 * AVG(w14::numeric / pend) FILTER (WHERE pend > 0), 2)                   AS person_14d
FROM y
GROUP BY hours
ORDER BY hours;


-- ---------------------------------------------------------------------
-- 26-2. 알림 단위 (엄격 / 느슨 / 중간값)
-- 결과(알아서 산 알림 %):
--   T    엄격7일 엄격14일  느슨7일 느슨14일  중간7일 중간14일
--   1    15.95   19.40     11.33   13.39     14.22   17.05
--   4    12.91   16.36     8.65    10.62     11.32   14.11
--   12   10.64   14.00     6.84    8.68      9.22    11.91
--   24   7.76    10.90     4.74    6.38      6.61    9.10
--   48   5.57    8.33      3.20    4.58      4.65    6.81
--   → 고른 T: 엄격 24→48, 느슨 24→24, 중간값 24→48.
--     여섯 방식 중 넷이 바뀜 → 흔들림. 48시간은 모든 방식·두 기간에서 절반 기준을 지킴.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH a AS (
    SELECT e.hours, e.user_id, e.ep,
        COUNT(*) FILTER (
            WHERE LEAST(p.first_same, p.first_similar, p.first_remove) IS NULL
               OR LEAST(p.first_same, p.first_similar, p.first_remove) >= e.send_time) AS pend,
        COUNT(*) FILTER (
            WHERE (LEAST(p.first_same, p.first_similar, p.first_remove) IS NULL
                OR LEAST(p.first_same, p.first_similar, p.first_remove) >= e.send_time)
              AND LEAST(p.first_same, p.first_similar) < e.send_time + INTERVAL '7 days')  AS b7,
        COUNT(*) FILTER (
            WHERE (LEAST(p.first_same, p.first_similar, p.first_remove) IS NULL
                OR LEAST(p.first_same, p.first_similar, p.first_remove) >= e.send_time)
              AND LEAST(p.first_same, p.first_similar) < e.send_time + INTERVAL '14 days') AS b14
    FROM cosmetics.alert_episodes e
    JOIN cosmetics.pair_times p
      ON  p.user_id   = e.user_id
      AND p.cart_time >= e.ep_start
      AND p.cart_time <= e.ep_end
    WHERE e.send_time < '2020-02-16 00:00:00+00'
    GROUP BY e.hours, e.user_id, e.ep
)
SELECT
    hours,
    ROUND(100.0 * COUNT(*) FILTER (WHERE b7  > 0)    / COUNT(*), 2)   AS strict_7d,
    ROUND(100.0 * COUNT(*) FILTER (WHERE b14 > 0)    / COUNT(*), 2)   AS strict_14d,
    ROUND(100.0 * COUNT(*) FILTER (WHERE b7  = pend) / COUNT(*), 2)   AS lenient_7d,
    ROUND(100.0 * COUNT(*) FILTER (WHERE b14 = pend) / COUNT(*), 2)   AS lenient_14d,
    ROUND(100 * AVG(b7::numeric  / pend), 2)                          AS mid_7d,
    ROUND(100 * AVG(b14::numeric / pend), 2)                          AS mid_14d
FROM a
WHERE pend > 0
GROUP BY hours
ORDER BY hours;

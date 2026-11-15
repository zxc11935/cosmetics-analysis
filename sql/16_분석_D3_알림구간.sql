-- =====================================================================
-- 16. 분석 순서 8: D3 사람 단위 알림 계산                (절차 5단계)
-- 왜: 실제 알림은 사람에게 한 통씩 가므로, 정해 둔 알림 규칙(정의서 D3)대로
--     보냈을 때 몇 통이 나가고, 그중 알림 없이도 산 비율이 얼마인지 보려고.
-- 결과: 단계별로 아래에 적는다.
-- =====================================================================


-- ---------------------------------------------------------------------
-- 16-1. 담기 테이블과 알림 구간
-- 왜: 새로 담으면 T 타이머가 다시 시작되므로, 같은 상품을 다시 담은 것까지 포함한
--     모든 담기 기록으로 "간격이 T보다 짧게 이어지는 묶음(알림 구간)"을 만들어야 해서.
--     구간의 마지막 담기 + T가 발송 시각이다. 최소 간격 M이 T 이하이면 이 결과가 정답.
--     T 5개(1·4·12·24·48시간)를 한 번에 만들었다.
-- ※ (6단계 V4 대조에서 찾음) 같은 초에 찍힌 담기의 순서를 정하지 않았다. 간격(LAG)과 구간 번호(SUM)를
--   다른 순서로 세면 같은 상품이 두 구간에 들어갈 수 있다. 지금 결과는 원본 줄 순서로 정한 Python 계산과
--   모든 T에서 같았다. 다시 돌릴 때는 두 ORDER BY에 원본 줄 번호(row_id)를 넣는 것이 안전하다.
--   마지막 담기의 접속(last_session)을 고르는 ARRAY_AGG도 같은 초면 순서가 정해지지 않는다. 결론 ④ 값은
--   원본 줄 순서로 고른 Python과 같았다(python/V4_추가_대조.py 6, V4_검증값_대조.py). 다시 돌릴 때는 여기에도 row_id를 넣는다.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

CREATE TABLE cosmetics.carts AS
SELECT user_id, product_id, user_session, event_time
FROM cosmetics.events_raw
WHERE event_type = 'cart';

CREATE INDEX ON cosmetics.carts (user_id, event_time);
ANALYZE cosmetics.carts;

CREATE TABLE cosmetics.alert_episodes AS
WITH t(hours) AS (
    VALUES (1), (4), (12), (24), (48)
),
g AS (
    SELECT t.hours, c.user_id, c.user_session, c.event_time,
           c.event_time - LAG(c.event_time)
               OVER (PARTITION BY t.hours, c.user_id ORDER BY c.event_time) AS gap
    FROM cosmetics.carts c
    CROSS JOIN t
),
e AS (
    SELECT hours, user_id, user_session, event_time,
           SUM(CASE WHEN gap IS NULL OR gap >= make_interval(hours => hours)
                    THEN 1 ELSE 0 END)
               OVER (PARTITION BY hours, user_id ORDER BY event_time
                     ROWS UNBOUNDED PRECEDING) AS ep
    FROM g
)
SELECT hours, user_id, ep,
       MIN(event_time)                                   AS ep_start,
       MAX(event_time)                                   AS ep_end,
       (ARRAY_AGG(user_session ORDER BY event_time DESC))[1] AS last_session,
       MAX(event_time) + make_interval(hours => hours)   AS send_time,
       COUNT(*)                                          AS cart_events
FROM e
GROUP BY hours, user_id, ep;

CREATE INDEX ON cosmetics.alert_episodes (hours, user_id, ep_start);
ANALYZE cosmetics.alert_episodes;


-- ---------------------------------------------------------------------
-- 16-2. 확인
-- 왜: T가 바뀌어도 사람 수는 같아야 하고, T가 길수록 구간은 줄고 구간당 담기는 늘어야 해서.
-- 결과:
--   T(시간)   구간       사람       구간당 평균 담기
--   1         833,380    398,308    6.92
--   4         771,143    398,308    7.48
--   12        726,033    398,308    7.95
--   24        674,658    398,308    8.55
--   48        627,615    398,308    9.19
--   → 세 조건 모두 맞음. 아직 '알림 후보'이고, 남은 상품이 있는 구간만 실제 알림이 된다.
-- ---------------------------------------------------------------------
SELECT
    hours,
    COUNT(*)                    AS episodes,
    COUNT(DISTINCT user_id)     AS users,
    ROUND(AVG(cart_events), 2)  AS avg_carts_per_episode
FROM cosmetics.alert_episodes
GROUP BY hours
ORDER BY hours;


-- ---------------------------------------------------------------------
-- 16-3. 상품마다 결론이 난 시각 (처음 담은 뒤 30일 안)
-- 왜: 발송 시각이 T마다 달라도 "발송 때 남아 있었나", "발송 뒤 7일 안에 알아서 샀나"를
--     바로 가리려고. 알림 구간이 길게 이어지면 10일로는 부족할 수 있어서 30일로 넓혔다.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

CREATE TABLE cosmetics.pair_times AS
SELECT f.user_id, f.product_id, f.category_id, f.cart_time,
    (SELECT MIN(p.event_time) FROM cosmetics.purchases p
     WHERE p.user_id = f.user_id AND p.product_id = f.product_id
       AND p.event_time >= f.cart_time
       AND p.event_time <  f.cart_time + INTERVAL '30 days') AS first_same,
    (SELECT MIN(p.event_time) FROM cosmetics.purchases p
     WHERE p.user_id = f.user_id AND p.category_id = f.category_id
       AND p.product_id <> f.product_id
       AND p.event_time >= f.cart_time
       AND p.event_time <  f.cart_time + INTERVAL '30 days') AS first_similar,
    (SELECT MIN(r.event_time) FROM cosmetics.removes r
     WHERE r.user_id = f.user_id AND r.product_id = f.product_id
       AND r.event_time >= f.cart_time
       AND r.event_time <  f.cart_time + INTERVAL '30 days') AS first_remove
FROM cosmetics.cart_first f;

CREATE INDEX ON cosmetics.pair_times (user_id, cart_time);
ANALYZE cosmetics.pair_times;


-- ---------------------------------------------------------------------
-- 16-4. 알림 구간마다 묶음 만들기
-- 왜: 구간에서 처음 담은 상품을 묶음으로 모아, 발송 때 남은 상품 수와
--     그중 발송 뒤 7일 안에 알아서 산 상품 수를 세려고.
--     새로 담은 상품이 없는 구간(다시 담기만 한 구간)은 빠진다.
--     발송 뒤 7일을 끝까지 보려고 발송 시각이 2020-02-23 이전인 구간만 썼다.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

CREATE TABLE cosmetics.alerts AS
SELECT e.hours, e.user_id, e.ep, e.ep_start, e.ep_end, e.send_time, e.last_session,
    COUNT(*) AS items,
    COUNT(*) FILTER (
        WHERE LEAST(p.first_same, p.first_similar, p.first_remove) IS NULL
           OR LEAST(p.first_same, p.first_similar, p.first_remove) >= e.send_time
    ) AS pending_items,
    COUNT(*) FILTER (
        WHERE (LEAST(p.first_same, p.first_similar, p.first_remove) IS NULL
            OR LEAST(p.first_same, p.first_similar, p.first_remove) >= e.send_time)
          AND LEAST(p.first_same, p.first_similar) < e.send_time + INTERVAL '7 days'
    ) AS pending_bought,
    COUNT(*) FILTER (
        WHERE e.send_time + INTERVAL '7 days' > p.cart_time + INTERVAL '30 days'
    ) AS beyond_window
FROM cosmetics.alert_episodes e
JOIN cosmetics.pair_times p
  ON  p.user_id   = e.user_id
  AND p.cart_time >= e.ep_start
  AND p.cart_time <= e.ep_end
WHERE e.send_time < '2020-02-23 00:00:00+00'
GROUP BY e.hours, e.user_id, e.ep, e.ep_start, e.ep_end, e.send_time, e.last_session;

ANALYZE cosmetics.alerts;


-- ---------------------------------------------------------------------
-- 16-5. 확인
-- 왜: T가 길수록 실제 알림(남은 상품이 있는 구간)은 줄고, 묶음 상품 수는 거의 같아야 하고,
--     30일 범위 밖 상품은 거의 없어야 해서.
-- 결과:
--   T    새 상품 있는 구간   실제 알림   묶음 상품    남은 상품    30일 밖
--   1    765,877             615,068     4,268,793    2,729,866    0
--   4    712,604             559,760     4,265,089    2,565,753    0
--   12   672,802             520,459     4,253,883    2,426,568    0
--   24   627,358             476,225     4,243,214    2,236,882    0
--   48   583,032             435,772     4,211,903    2,064,078    696
--   → 세 조건 모두 맞음. 48시간 알림은 1시간보다 29.2% 적음.
--     알림 한 통의 남은 상품은 평균 4.4~4.7개.
--     48시간 남은 상품(2,064,078)은 D1 48시간 대기 쌍(2,106,808)과 비슷한 수준.
--     30일 밖 696개는 남은 상품의 0.03%로 무시.
-- ---------------------------------------------------------------------
SELECT
    hours,
    COUNT(*)                                  AS episodes_with_new_items,
    COUNT(*) FILTER (WHERE pending_items > 0) AS alerts,
    SUM(items)                                AS items,
    SUM(pending_items)                        AS pending_items,
    SUM(beyond_window)                        AS beyond_window
FROM cosmetics.alerts
GROUP BY hours
ORDER BY hours;


-- ---------------------------------------------------------------------
-- 16-6. T마다 알림 수, 받는 사람, 알림 없이도 산 비율, 1인당 알림 수
-- 왜: 사람 단위로 바꿔도 48시간이 나은지, 스팸 걱정(7일에 3통 넘게 받는 사람)이
--     T마다 얼마나 되는지 보려고. 최소 간격 M이 없는(M ≤ T) 경우의 값이다.
-- 결과:
--   T    알림       받는 사람   통당 상품   엄격     느슨     7일 3통 초과   7일 최대
--   1    615,068    324,671     4.44        15.95%   11.35%   4.05%          22
--   4    559,760    318,845     4.58        12.93%    8.67%   2.66%          14
--   12   520,459    314,872     4.66        10.65%    6.86%   1.62%           8
--   24   476,225    309,936     4.70         7.77%    4.76%   0.49%           5
--   48   435,772    305,103     4.74         5.57%    3.21%   0.00%           4
--   → 48시간은 1시간보다 알림 29.2% 적고, 받는 사람은 6.0%만 적음.
--     알림 없이도 산 비율은 엄격 기준 2.9배 낮음(6통 중 1통 → 18통 중 1통).
--     24·48시간은 M 없이도 '3통 초과 1% 이하' 기준 통과. 1·4·12시간은 M 계산 필요.
--     예측과 달리 엄격한 값(5.57%)이 쌍 단위(7.48%)보다 낮음(정의서 D3 참고).
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH a AS (
    SELECT * FROM cosmetics.alerts WHERE pending_items > 0
),
f AS (
    SELECT a.*,
           COUNT(*) OVER (PARTITION BY hours, user_id ORDER BY send_time
                          RANGE BETWEEN CURRENT ROW AND INTERVAL '7 days' FOLLOWING) AS n7
    FROM a
)
SELECT
    hours,
    COUNT(*)                                                         AS alerts,
    COUNT(DISTINCT user_id)                                          AS people,
    ROUND(AVG(pending_items), 2)                                     AS items_per_alert,
    ROUND(100.0 * COUNT(*) FILTER (WHERE pending_bought > 0) / COUNT(*), 2)             AS strict_pct,
    ROUND(100.0 * COUNT(*) FILTER (WHERE pending_bought = pending_items) / COUNT(*), 2) AS lenient_pct,
    ROUND(100.0 * COUNT(DISTINCT user_id) FILTER (WHERE n7 > 3)
                / COUNT(DISTINCT user_id), 2)                        AS over3_in_7d_pct,
    MAX(n7)                                                          AS max_in_7d
FROM f
GROUP BY hours
ORDER BY hours;


-- ---------------------------------------------------------------------
-- 16-7. 48시간 알림을 등급별로
-- 왜: 사람 단위 알림에서도 신호 개수 등급의 순서가 유지되는지, 등급 크기는 어떤지 보려고.
--     돌아옴 = 구간 마지막 담기 뒤 ~ 발송 전에 다른 접속을 새로 시작.
--     최근 구매 = 구간 첫 담기 전 30일 안 구매(그래서 11월 이후 구간만).
-- 결과:
--   등급   알림      비중    통당 상품   엄격     느슨
--   높음   10,888    3.6%    5.53        16.44%   9.48%
--   중간   82,833    27.0%   5.29         9.63%   5.52%
--   낮음   212,513   69.4%   5.10         4.41%   2.57%
--   → 순서 유지(1.71배, 2.18배). 그러나 '높음'이 알림의 3.6%로 작아짐(쌍 단위 8.4%).
--     A/B 설계는 2등급(신호 있음 30.6%, 엄격 10.42% / 없음 69.4%, 4.41%)으로 하고,
--     3등급은 보고와 사후 분석에 쓰기로 함(정의서 '결정 기록' 6번).
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH a AS (
    SELECT a.*,
        EXISTS (SELECT 1 FROM cosmetics.sessions s
                WHERE s.user_id = a.user_id
                  AND s.session_start > a.ep_end
                  AND s.session_start < a.send_time
                  AND s.user_session <> a.last_session)   AS returned,
        EXISTS (SELECT 1 FROM cosmetics.purchases b
                WHERE b.user_id = a.user_id
                  AND b.event_time >= a.ep_start - INTERVAL '30 days'
                  AND b.event_time <  a.ep_start)          AS bought_before
    FROM cosmetics.alerts a
    WHERE a.hours = 48
      AND a.pending_items > 0
      AND a.ep_start >= '2019-11-01 00:00:00+00'
)
SELECT
    CASE returned::int + bought_before::int
         WHEN 2 THEN '1_높음' WHEN 1 THEN '2_중간' ELSE '3_낮음' END AS tier,
    COUNT(*)                                                           AS alerts,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 1)                 AS share_pct,
    ROUND(AVG(pending_items), 2)                                       AS items_per_alert,
    ROUND(100.0 * COUNT(*) FILTER (WHERE pending_bought > 0) / COUNT(*), 2)             AS strict_pct,
    ROUND(100.0 * COUNT(*) FILTER (WHERE pending_bought = pending_items) / COUNT(*), 2) AS lenient_pct
FROM a
GROUP BY 1
ORDER BY 1;

-- =====================================================================
-- 07. 분석 순서 1: D1 발송 시점별 발송량과 낭비율      (절차 5단계)
-- 왜: "담은 지 몇 시간 뒤에 알림을 보낼까"에 답하려고.
--     늦게 보낼수록 어차피 스스로 살 쌍이 빠져 낭비가 줄어드는데,
--     그 대신 받는 쌍도 줄어든다. 시점별로 둘을 함께 보려고.
-- 결과: 미리 정한 규칙(낭비율이 1시간 때의 절반 이하가 되는 가장 이른 시점)으로
--       1차 추천 시점은 48시간. 정의서 D1 참고.
-- =====================================================================


-- ---------------------------------------------------------------------
-- 7-1. 담은 쌍마다 처음 산 시각·같은 류를 처음 산 시각·처음 뺀 시각 저장
-- 왜: 이 세 시각만 있으면 발송 시점이 몇 시간이든 대기 쌍과 낭비를 바로 셀 수 있어서.
--     H6~H10에서도 계속 다시 쓴다.
--     가장 늦은 발송 시점(72시간) + 그 뒤 7일 = 10일까지만 찾으면 되고,
--     모든 시점을 같은 쌍으로 비교하려고 2020-02-20 이전에 담은 쌍만 썼다.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

CREATE TABLE cosmetics.cart_times AS
SELECT c.user_id, c.product_id, c.category_id, c.cart_time,
    (SELECT MIN(p.event_time) FROM cosmetics.purchases p
     WHERE p.user_id = c.user_id AND p.product_id = c.product_id
       AND p.event_time >= c.cart_time
       AND p.event_time <  c.cart_time + INTERVAL '10 days') AS first_same,
    (SELECT MIN(p.event_time) FROM cosmetics.purchases p
     WHERE p.user_id = c.user_id AND p.category_id = c.category_id
       AND p.product_id <> c.product_id
       AND p.event_time >= c.cart_time
       AND p.event_time <  c.cart_time + INTERVAL '10 days') AS first_similar,
    (SELECT MIN(r.event_time) FROM cosmetics.removes r
     WHERE r.user_id = c.user_id AND r.product_id = c.product_id
       AND r.event_time >= c.cart_time
       AND r.event_time <  c.cart_time + INTERVAL '10 days') AS first_remove
FROM cosmetics.cart_pairs c
WHERE c.cart_time < '2020-02-20 00:00:00+00';

ANALYZE cosmetics.cart_times;


-- ---------------------------------------------------------------------
-- 7-2. 확인
-- 왜: 새 테이블이 이미 확인된 cart_outcomes와 같은 답을 내는지 보려고.
--     같은 조건을 두 테이블에서 따로 센 것이라 같아야 한다.
-- 결과: 952,427 / 952,427 → 일치
-- ---------------------------------------------------------------------
SELECT
    (SELECT COUNT(*) FROM cosmetics.cart_times
     WHERE first_same < cart_time + INTERVAL '7 days')   AS from_cart_times,
    (SELECT COUNT(*) FROM cosmetics.cart_outcomes
     WHERE cart_time < '2020-02-20 00:00:00+00'
       AND bought_same)                                  AS from_cart_outcomes;


-- ---------------------------------------------------------------------
-- 7-3. 발송 시점별 발송량과 낭비율
-- 왜: 발송 시점 9개마다 "알림을 받을 쌍(대기 쌍)"과
--     "그중 알림 없이도 7일 안에 스스로 산 쌍(낭비)"을 세려고.
--     4시간·10시간은 업계 도구 기본값이라 비교용으로 넣었다(정의서 D1).
-- 결과:
--   시점   단순 기준    대기 쌍      낭비       낭비율
--   1      3,649,561    2,798,528    527,812    18.86%
--   3      3,540,524    2,589,747    395,011    15.25%
--   4      3,523,102    2,552,079    373,438    14.63%
--   6      3,502,274    2,506,235    347,484    13.86%
--   10     3,478,498    2,448,559    316,603    12.93%
--   12     3,466,395    2,420,018    301,131    12.44%
--   24     3,401,266    2,260,175    222,525     9.85%
--   48     3,343,295    2,106,808    157,683     7.48%
--   72     3,310,157    2,009,355    123,052     6.12%
--   → 1시간 낭비율의 절반(9.43%) 이하가 되는 첫 시점은 48시간.
--     24시간은 9.85%로 0.42%p 모자랐다.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH t(hours) AS (
    VALUES (1), (3), (4), (6), (10), (12), (24), (48), (72)
),
c AS (
    SELECT cart_time, first_same,
           LEAST(first_same, first_similar)               AS first_buy,
           LEAST(first_same, first_similar, first_remove) AS first_resolved
    FROM cosmetics.cart_times
),
x AS (
    SELECT t.hours, c.*,
           c.cart_time + make_interval(hours => t.hours) AS send_time
    FROM c CROSS JOIN t
)
SELECT
    hours,
    COUNT(*) FILTER (WHERE first_same IS NULL OR first_same >= send_time)          AS simple_targets,
    COUNT(*) FILTER (WHERE first_resolved IS NULL OR first_resolved >= send_time)  AS pending,
    COUNT(*) FILTER (WHERE (first_resolved IS NULL OR first_resolved >= send_time)
                       AND first_buy < send_time + INTERVAL '7 days')              AS wasted,
    ROUND(100.0 *
        COUNT(*) FILTER (WHERE (first_resolved IS NULL OR first_resolved >= send_time)
                           AND first_buy < send_time + INTERVAL '7 days')
      / COUNT(*) FILTER (WHERE first_resolved IS NULL OR first_resolved >= send_time), 2) AS waste_pct
FROM x
GROUP BY hours
ORDER BY hours;

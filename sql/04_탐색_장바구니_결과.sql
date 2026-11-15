-- =====================================================================
-- 04. 탐색: 담은 상품은 언제, 어떻게 끝나나          (절차 5단계 이전 탐색)
-- 왜: 장바구니 알림을 "누구에게, 언제" 보낼지 정하기 전에,
--     담은 상품이 실제로 어떻게 끝나는지부터 알아야 해서.
-- 결과: 정의서 M1~M4
-- ※ M2~M4는 7일 동안의 결과를 다 본 뒤 나눈 것이라 발송 규칙에 그대로 쓰지 않는다.
-- =====================================================================


-- ---------------------------------------------------------------------
-- 4-1. 담은 뒤 1시간·하루·7일 안에 샀나                  (정의서 M1)
-- 왜: "사지 않았다"를 언제까지로 보느냐에 따라 이탈 규모가 얼마나 바뀌는지 보려고.
--     7일을 끝까지 볼 수 있게 2020-02-23 이전에 담은 쌍만 썼다.
-- ※ 작업 테이블을 만들기 전이라 원본을 직접 썼다. 몇 분 걸린다.
-- 결과: 4,269,263쌍 / 1시간 556,034 / 하루 808,028 / 7일 967,898
-- ---------------------------------------------------------------------
WITH first_cart AS (
    SELECT user_id, product_id, MIN(event_time) AS cart_time
    FROM cosmetics.events_raw
    WHERE event_type = 'cart'
    GROUP BY user_id, product_id
),
cart_to_buy AS (
    SELECT c.user_id, c.product_id, c.cart_time,
           MIN(p.event_time) AS buy_time
    FROM first_cart c
    LEFT JOIN cosmetics.events_raw p
           ON  p.user_id    = c.user_id
           AND p.product_id = c.product_id
           AND p.event_type = 'purchase'
           AND p.event_time >= c.cart_time
    WHERE c.cart_time < '2020-02-23 00:00:00+00'
    GROUP BY c.user_id, c.product_id, c.cart_time
)
SELECT
    COUNT(*)                                                         AS cart_pairs,
    COUNT(*) FILTER (WHERE buy_time < cart_time + INTERVAL '1 hour') AS bought_1h,
    COUNT(*) FILTER (WHERE buy_time < cart_time + INTERVAL '1 day')  AS bought_1d,
    COUNT(*) FILTER (WHERE buy_time < cart_time + INTERVAL '7 days') AS bought_7d
FROM cart_to_buy;


-- ---------------------------------------------------------------------
-- 4-2. 담은 상품의 7일 결과를 4가지로 나눠 저장            (정의서 M2, M3)
-- 왜: 그 상품을 안 샀어도 같은 류의 상품을 샀거나 직접 뺀 경우가 있어서,
--     담은 상품이 일주일 안에 어떻게 끝났는지 나눠 두려고.
--     다음 분석에서 다시 계산하지 않도록 테이블로 저장했다.
-- ※ 같은 논리를 화면에 바로 보여 주는 버전으로 먼저 실행해 M2 값을 얻었고,
--   그걸 테이블로 저장한 게 이 쿼리다.
-- 결과(분류 쿼리): 같은 상품 구매 967,898 / 같은 카테고리 다른 상품 구매 389,924
--                  뺐음 1,098,634 / 그대로 남음 1,812,807
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

CREATE TABLE cosmetics.cart_outcomes AS
WITH pairs AS (
    SELECT c.*,
        EXISTS (SELECT 1 FROM cosmetics.purchases p
                WHERE p.user_id = c.user_id AND p.product_id = c.product_id
                  AND p.event_time >= c.cart_time
                  AND p.event_time <  c.cart_time + INTERVAL '7 days') AS bought_same,
        EXISTS (SELECT 1 FROM cosmetics.purchases p
                WHERE p.user_id = c.user_id AND p.category_id = c.category_id
                  AND p.product_id <> c.product_id
                  AND p.event_time >= c.cart_time
                  AND p.event_time <  c.cart_time + INTERVAL '7 days') AS bought_similar,
        EXISTS (SELECT 1 FROM cosmetics.removes r
                WHERE r.user_id = c.user_id AND r.product_id = c.product_id
                  AND r.event_time >= c.cart_time
                  AND r.event_time <  c.cart_time + INTERVAL '7 days') AS removed
    FROM cosmetics.cart_pairs c
    WHERE c.cart_time < '2020-02-23 00:00:00+00'
)
SELECT pairs.*,
    CASE WHEN bought_same    THEN '1_같은 상품 구매'
         WHEN bought_similar THEN '2_같은 카테고리 다른 상품 구매'
         WHEN removed        THEN '3_뺐음'
         ELSE                     '4_그대로 남음'
    END AS outcome
FROM pairs;

ANALYZE cosmetics.cart_outcomes;


-- ---------------------------------------------------------------------
-- 4-3. 저장한 테이블 확인
-- 왜: 저장한 테이블이 4-2의 분류 결과와 같은지 보려고.
-- 결과(2026-11-06): 같은 상품 구매 967,898 (22.7%) / 같은 카테고리 다른 상품 구매 389,924 (9.1%)
--                   뺐음 1,098,634 (25.7%) / 그대로 남음 1,812,807 (42.5%)
--                   → 4-2 분류 결과와 모두 일치
-- ---------------------------------------------------------------------
SELECT
    outcome,
    COUNT(*)                                           AS pairs,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 1) AS pct
FROM cosmetics.cart_outcomes
GROUP BY outcome
ORDER BY outcome;


-- ---------------------------------------------------------------------
-- 4-4. 남긴 상품과 뺀 상품, 나중에 다시 샀나               (정의서 M4)
-- 왜: 내 가설("다른 걸 사고 남겨 둔 상품은 까먹은 것")을 확인하려고.
--     남겨 두고 다른 걸 사 간 사람이 나중에 돌아와 그 상품을 사는지,
--     직접 뺀 상품과 비교했다.
--     30일째까지 지켜보려고 2020-01-31 이전에 담은 쌍만 썼다.
-- 결과:
--   7일 결과      다른 상품 구매   쌍          나중 구매   비율
--   뺐음          없음             679,528     9,127       1.34%
--   뺐음          있음             237,460     1,962       0.83%
--   그대로 남음   없음             1,491,843   65,327      4.38%
--   그대로 남음   있음             5,701       153         2.68%
--   → 남긴 상품이 뺀 상품보다 약 3.6배 더 다시 팔림.
--     "남겨 두고 다른 걸 산" 경우 자체가 남은 쌍의 0.38%로 드묾.
-- ---------------------------------------------------------------------
WITH base AS (
    SELECT o.outcome,
        EXISTS (SELECT 1 FROM cosmetics.purchases p
                WHERE p.user_id = o.user_id AND p.product_id <> o.product_id
                  AND p.event_time >= o.cart_time
                  AND p.event_time <  o.cart_time + INTERVAL '7 days')  AS bought_other_7d,
        EXISTS (SELECT 1 FROM cosmetics.purchases p
                WHERE p.user_id = o.user_id AND p.product_id = o.product_id
                  AND p.event_time >= o.cart_time + INTERVAL '7 days'
                  AND p.event_time <  o.cart_time + INTERVAL '30 days') AS later_same
    FROM cosmetics.cart_outcomes o
    WHERE o.outcome IN ('3_뺐음', '4_그대로 남음')
      AND o.cart_time < '2020-01-31 00:00:00+00'
)
SELECT
    outcome,
    bought_other_7d,
    COUNT(*)                                                         AS pairs,
    COUNT(*) FILTER (WHERE later_same)                               AS later_bought,
    ROUND(100.0 * COUNT(*) FILTER (WHERE later_same) / COUNT(*), 2)  AS later_pct
FROM base
GROUP BY outcome, bought_other_7d
ORDER BY outcome, bought_other_7d;

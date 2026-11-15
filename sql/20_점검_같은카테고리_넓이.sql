-- =====================================================================
-- 20. 점검 I5: 같은 카테고리의 넓이                    (6단계 전 점검)
-- 왜: "같은 카테고리 다른 상품을 샀으면 그 상품은 끝"이라는 규칙과
--     "뺀 손님은 갈아탄다"(sql/19)는 해석은 카테고리 번호가 좁을 때만 성립한다.
--     번호가 얼마나 넓은지 보고, 같은 카테고리를 빼도 결론이 버티는지 보려고.
--     판단 기준은 결과 전에 docs/05 '확인 2'에 적었다.
-- 결과 요약: 쌍 하나가 속한 번호의 평균 상품 수 564개로 넓다. 남은 이름은 16개 번호뿐이고
--     화장품몰과 안 맞는 이름이라 쓸 수 없다. 그러나 같은 카테고리를 빼도
--     알림 감소 18.4% → 18.1%, 등급 배수 2.36배 → 2.31~2.36배로 결론은 그대로.
--     흔들리는 건 느슨한 값(3.21% → 같은 상품만 치면 1.71%)뿐.
-- 실행일: 2026-11-07
-- =====================================================================


-- ---------------------------------------------------------------------
-- 20-1. 카테고리 번호 하나에 상품이 몇 개나 들어 있나
-- 왜: 번호가 넓으면 "같은 카테고리 다른 상품"의 범위가 넓어져서.
--     번호 수 기준과 담긴 쌍 기준을 같이 봐야 실제 영향이 보인다.
-- 결과: 번호 473개, 번호당 상품 수 중앙값 35개, 최대 3,287개.
--       상품 100개 이상 번호에 속한 쌍 77.8%, 500개 이상 33.4%,
--       쌍 하나가 속한 번호의 평균 상품 수 564개.
-- ---------------------------------------------------------------------
WITH c AS (
    SELECT category_id,
           COUNT(*)                   AS pairs,
           COUNT(DISTINCT product_id) AS products
    FROM cosmetics.cart_first
    GROUP BY category_id
)
SELECT
    COUNT(*)                                                         AS categories,
    PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY products)            AS median_products,
    MAX(products)                                                    AS max_products,
    ROUND(100.0 * SUM(pairs) FILTER (WHERE products >= 100) / SUM(pairs), 1) AS pairs_in_100plus_pct,
    ROUND(100.0 * SUM(pairs) FILTER (WHERE products >= 500) / SUM(pairs), 1) AS pairs_in_500plus_pct,
    ROUND(SUM(pairs * products)::numeric / SUM(pairs), 0)            AS pair_weighted_avg_products
FROM c;


-- ---------------------------------------------------------------------
-- 20-2. 이름이 남아 있는 번호는 어떤 이름인가 (계획서의 '이름 복원 가능성')
-- 왜: 이름이 남은 번호가 있으면 번호가 어느 수준의 분류인지 짐작할 수 있어서.
-- 결과: 이름이 남은 번호 16개, 담긴 쌍 47,517(약 1.1%). 번호마다 이름 1종류.
--       같은 이름(furniture.bathroom.bath)이 번호 5개에 붙어 이름보다 번호가 잘다.
--       그러나 이름이 잉크 카트리지·청소기·욕실 가구·장갑 등 화장품몰과 안 맞아
--       범용 분류표에서 잘못 붙은 것으로 보인다(추정) → 이름 빌려 쓰기 불가.
-- ---------------------------------------------------------------------
WITH named AS (
    SELECT category_id,
           COUNT(DISTINCT category_code) AS name_kinds,
           MIN(category_code)            AS a_name
    FROM cosmetics.events_raw
    WHERE category_code IS NOT NULL
    GROUP BY category_id
)
SELECT n.category_id, n.name_kinds, n.a_name,
       COUNT(*)                     AS pairs,
       COUNT(DISTINCT f.product_id) AS products
FROM named n
JOIN cosmetics.cart_first f USING (category_id)
GROUP BY n.category_id, n.name_kinds, n.a_name
ORDER BY pairs DESC
LIMIT 20;


-- ---------------------------------------------------------------------
-- 20-3. 같은 카테고리를 '끝'으로 치지 않고 48시간 알림 다시 계산
-- 왜: 번호가 넓어도 결론이 버티는지 보려고. 남은 상품은 같은 상품 구매·빼기만으로 정하고,
--     알아서 산 것은 같은 상품만(same) / 같은 카테고리 포함(any, 발송 뒤 구매만) 두 가지로 셌다.
-- 결과:
--   무리               알림      상품        통당   엄격(같은 상품)  느슨(같은 상품)  엄격(포함)  느슨(포함)
--   10월(등급 없음)    129,837   482,869     3.72   3.62%            1.19%            3.97%       2.25%
--   신호 있음          94,319    500,177     5.30   9.23%            3.16%            10.37%      5.95%
--   신호 없음          213,014   1,085,578   5.10   3.99%            1.39%            4.40%       2.57%
--   전체               437,170   2,068,624   4.73   5.01%            1.71%            5.56%       3.20%
--   → 알림 감소: 1 − 437,170 ÷ 533,792 = 18.1% (원래 18.4%) → 기준(9.2%) 이상, 18.4% 유지
--     상품 감소: 1 − 2,068,624 ÷ 3,329,736 = 37.9% (원래 38.0%)
--     등급 배수: 2.31배(같은 상품 엄격), 2.36배(포함 엄격) → 기준(1.2배) 이상, 등급 유지
--     발송 전 같은 카테고리 구매는 대부분 빼기와 함께 일어나서(sql/19의 '갈아탐')
--     빼기만으로도 거의 다 걸러진다 → 규칙에서 같은 카테고리 조건이 바꾸는 건 0.3%뿐.
--     흔들리는 건 '알아서 산' 쪽 정의: 같은 상품만 치면 느슨한 값 1.71%(원래 3.21%).
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH a AS (
    SELECT e.user_id, e.ep, e.ep_start, e.ep_end, e.send_time, e.last_session,
        COUNT(*) FILTER (
            WHERE LEAST(p.first_same, p.first_remove) IS NULL
               OR LEAST(p.first_same, p.first_remove) >= e.send_time) AS pend,
        COUNT(*) FILTER (
            WHERE (LEAST(p.first_same, p.first_remove) IS NULL
                OR LEAST(p.first_same, p.first_remove) >= e.send_time)
              AND p.first_same < e.send_time + INTERVAL '7 days') AS bought_same,
        COUNT(*) FILTER (
            WHERE (LEAST(p.first_same, p.first_remove) IS NULL
                OR LEAST(p.first_same, p.first_remove) >= e.send_time)
              AND (p.first_same < e.send_time + INTERVAL '7 days'
                   OR (p.first_similar >= e.send_time
                       AND p.first_similar < e.send_time + INTERVAL '7 days'))) AS bought_any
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
    SELECT a.*,
        CASE
          WHEN a.ep_start < '2019-11-01 00:00:00+00' THEN '0_10월(등급 없음)'
          WHEN EXISTS (SELECT 1 FROM cosmetics.sessions x
                       WHERE x.user_id = a.user_id
                         AND x.session_start > a.ep_end
                         AND x.session_start < a.send_time
                         AND x.user_session <> a.last_session)
            OR EXISTS (SELECT 1 FROM cosmetics.purchases b
                       WHERE b.user_id = a.user_id
                         AND b.event_time >= a.ep_start - INTERVAL '30 days'
                         AND b.event_time <  a.ep_start)
               THEN '1_신호 있음'
          ELSE '2_신호 없음'
        END AS tier
    FROM a
    WHERE a.pend > 0
)
SELECT
    COALESCE(tier, '전체')                                                   AS grp,
    COUNT(*)                                                                 AS alerts,
    SUM(pend)                                                                AS items,
    ROUND(AVG(pend), 2)                                                      AS items_per_alert,
    ROUND(100.0 * COUNT(*) FILTER (WHERE bought_same > 0) / COUNT(*), 2)     AS strict_same,
    ROUND(100.0 * COUNT(*) FILTER (WHERE bought_same = pend) / COUNT(*), 2)  AS lenient_same,
    ROUND(100.0 * COUNT(*) FILTER (WHERE bought_any > 0) / COUNT(*), 2)      AS strict_any,
    ROUND(100.0 * COUNT(*) FILTER (WHERE bought_any = pend) / COUNT(*), 2)   AS lenient_any
FROM s
GROUP BY ROLLUP (tier)
ORDER BY grp;

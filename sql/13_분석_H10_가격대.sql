-- =====================================================================
-- 13. 분석 순서 6: H10 가격대                          (절차 5단계)
-- 왜: 비싼 상품과 싼 상품이 "어차피 스스로 살 비율(낭비율)"이 다른지 보려고.
--     가격 단위를 몰라서 금액이 아니라 상대 구간(4등분)으로만 본다.
-- 결과: 가장 싼 구간 9.05% vs 가장 비싼 구간 6.25%, 1.45배 → 1차 통과.
--       달마다 같은 방향(13-2), H6·H7 네 칸 안에서도 1.2배 이상(13-3) → 가격은 별개의 신호.
--       그룹을 실제로 나누는 방식은 정의서 H10 참고.
-- =====================================================================


-- ---------------------------------------------------------------------
-- 13-1. 가격 4등분별 낭비율
-- 왜: 0원·음수 가격은 가격을 쓰는 분석에서만 빼기로 한 규칙(정의서 4-1)에 따라 뺐다.
--     4등분은 경계값을 정하는 데만 쓰고(13-1a), 낭비율은 경계로 나눈 구간에서 센다(13-1b).
--     경계 가격에 같은 가격의 쌍이 많아서(1.73에 42,980쌍, 3.33에 14,864쌍, 5.56에 46,526쌍), 대기 쌍을
--     정확히 4분의 1씩 자르면 같은 가격의 쌍이 두 구간으로 갈리고 어느 쪽에 가는지가 줄 순서에 달린다.
--     경계로 나누면 같은 가격은 같은 구간에 들어가고, 13-2·13-3의 "1.73 이하 / 5.56 초과"와 구간이 같다.
-- 결과(13-1a): 경계 1.73 / 3.33 / 5.56 (구간별 최소 ~ 최대: 0.05 ~ 1.73, 1.73 ~ 3.33, 3.33 ~ 5.56, 5.56 ~ 327.78)
-- 결과(13-1b):
--   구간   가격 범위              대기 쌍(비중)        낭비율
--   1      1.73 이하              540,646 (25.9%)     9.05%
--   2      1.73 초과 3.33 이하    515,703 (24.7%)     7.46%
--   3      3.33 초과 5.56 이하    544,188 (26.1%)     7.21%
--   4      5.56 초과              487,706 (23.4%)     6.25%
--   → 합계 2,088,243 = D1 48시간 대기 쌍 2,106,808에서 가격 0 이하 18,565쌍 제외. 1구간 ÷ 4구간 = 1.45배.
--     원본 CSV에서 Python으로 다시 계산해도 같다(python/V4_검증값_대조.py C).
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH pending AS (
    SELECT f.cart_price,
           (LEAST(t.first_same, t.first_similar)
              < t.cart_time + INTERVAL '48 hours' + INTERVAL '7 days') AS wasted
    FROM cosmetics.cart_times t
    JOIN cosmetics.cart_first f USING (user_id, product_id)
    WHERE (LEAST(t.first_same, t.first_similar, t.first_remove) IS NULL
        OR LEAST(t.first_same, t.first_similar, t.first_remove)
             >= t.cart_time + INTERVAL '48 hours')
      AND f.cart_price > 0
),
q AS (
    SELECT cart_price, wasted,
           NTILE(4) OVER (ORDER BY cart_price) AS quartile
    FROM pending
)
-- 13-1a. 4등분 경계값(구간별 최소·최대 가격)
SELECT
    quartile,
    MIN(cart_price)                                             AS min_price,
    MAX(cart_price)                                             AS max_price
FROM q
GROUP BY quartile
ORDER BY quartile;

-- 13-1b. 경계로 나눈 구간별 낭비율 (pending은 13-1a와 같다)
WITH pending AS (
    SELECT f.cart_price,
           (LEAST(t.first_same, t.first_similar)
              < t.cart_time + INTERVAL '48 hours' + INTERVAL '7 days') AS wasted
    FROM cosmetics.cart_times t
    JOIN cosmetics.cart_first f USING (user_id, product_id)
    WHERE (LEAST(t.first_same, t.first_similar, t.first_remove) IS NULL
        OR LEAST(t.first_same, t.first_similar, t.first_remove)
             >= t.cart_time + INTERVAL '48 hours')
      AND f.cart_price > 0
)
SELECT
    CASE WHEN cart_price <= 1.73 THEN 1
         WHEN cart_price <= 3.33 THEN 2
         WHEN cart_price <= 5.56 THEN 3
         ELSE 4 END                                             AS band,
    COUNT(*)                                                    AS pending,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 1)          AS share_pct,
    ROUND(100.0 * COUNT(*) FILTER (WHERE wasted) / COUNT(*), 2) AS waste_pct
FROM pending
GROUP BY 1
ORDER BY 1;


-- ---------------------------------------------------------------------
-- 13-2. 달마다 같은가
-- 왜: 채택 조건 중 '달마다 같은 방향'을 보려고.
--     달마다 다시 4등분하면 '싼 상품'의 뜻이 달라져서, 전체 경계(1.73, 5.56)를 고정해서 썼다.
-- 결과:
--   달        싼 상품 낭비율   비싼 상품 낭비율   배수
--   2019-10   8.65%            5.67%              1.53
--   2019-11   9.79%            6.96%              1.41
--   2019-12   8.53%            5.76%              1.48
--   2020-01   9.57%            6.80%              1.41
--   2020-02   8.32%            5.87%              1.42
--   전체      9.05%            6.25%              1.45  (13-1의 1구간 ÷ 4구간과 같다)
--   → 모든 달 같은 방향, 1.41~1.53배.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH pending AS (
    SELECT to_char(t.cart_time AT TIME ZONE 'UTC', 'YYYY-MM') AS cart_month,
           f.cart_price,
           (LEAST(t.first_same, t.first_similar)
              < t.cart_time + INTERVAL '48 hours' + INTERVAL '7 days') AS wasted
    FROM cosmetics.cart_times t
    JOIN cosmetics.cart_first f USING (user_id, product_id)
    WHERE (LEAST(t.first_same, t.first_similar, t.first_remove) IS NULL
        OR LEAST(t.first_same, t.first_similar, t.first_remove)
             >= t.cart_time + INTERVAL '48 hours')
      AND f.cart_price > 0
),
s AS (
    SELECT cart_month,
        COUNT(*) FILTER (WHERE cart_price <= 1.73)            AS cheap_n,
        COUNT(*) FILTER (WHERE cart_price <= 1.73 AND wasted) AS cheap_wasted,
        COUNT(*) FILTER (WHERE cart_price >  5.56)            AS pricey_n,
        COUNT(*) FILTER (WHERE cart_price >  5.56 AND wasted) AS pricey_wasted
    FROM pending
    GROUP BY ROLLUP (cart_month)
)
SELECT
    COALESCE(cart_month, '전체')                               AS cart_month,
    ROUND(100.0 * cheap_wasted  / NULLIF(cheap_n, 0), 2)       AS cheap_waste_pct,
    ROUND(100.0 * pricey_wasted / NULLIF(pricey_n, 0), 2)      AS pricey_waste_pct,
    ROUND((1.0 * cheap_wasted / NULLIF(cheap_n, 0))
        / NULLIF(1.0 * pricey_wasted / NULLIF(pricey_n, 0), 0), 2) AS ratio
FROM s
ORDER BY cart_month;


-- ---------------------------------------------------------------------
-- 13-3. H6·H7 네 칸과 겹치는가
-- 왜: 가격 차이가 H6(돌아옴)·H7(최근 구매)이 이미 잡은 차이를 다시 센 것인지 보려고.
--     조각 비중은 칸 안이 아니라 전체 대기 쌍 기준(5% 조건 확인용).
-- 결과:
--   H6          H7               싼 조각   비싼 조각   싼 낭비율   비싼 낭비율   배수
--   돌아옴      최근 구매 있음   2.5%      1.6%        20.03%      16.17%        1.24
--   돌아옴      없음             8.7%      6.7%        11.34%       8.60%        1.32
--   안 돌아옴   최근 구매 있음   2.3%      1.8%        13.78%       9.77%        1.41
--   안 돌아옴   없음             12.7%     13.0%        4.73%       3.68%        1.28
--   → 네 칸 모두 1.2배 이상 → 가격은 별개의 신호.
--     '최근 구매 있음' 두 칸은 조각이 5% 미만이라 그 칸에서는 나눌 수 없음.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH x AS (
    SELECT (h.reviewed OR h.returned) AS came_back,
           h.wasted,
           f.cart_price,
           EXISTS (SELECT 1 FROM cosmetics.purchases b
                   WHERE b.user_id = h.user_id
                     AND b.event_time >= h.cart_time - INTERVAL '30 days'
                     AND b.event_time <  h.cart_time) AS bought_before
    FROM cosmetics.h6_pairs h
    JOIN cosmetics.cart_first f USING (user_id, product_id)
    WHERE h.cart_time >= '2019-11-01 00:00:00+00'
      AND f.cart_price > 0
)
SELECT
    CASE WHEN came_back     THEN '1_돌아옴'       ELSE '2_안 돌아옴' END AS h6,
    CASE WHEN bought_before THEN '1_최근 구매 있음' ELSE '2_없음'     END AS h7,
    ROUND(100.0 * COUNT(*) FILTER (WHERE cart_price <= 1.73)
                / SUM(COUNT(*)) OVER (), 1)                          AS cheap_share,
    ROUND(100.0 * COUNT(*) FILTER (WHERE cart_price >  5.56)
                / SUM(COUNT(*)) OVER (), 1)                          AS pricey_share,
    ROUND(100.0 * COUNT(*) FILTER (WHERE cart_price <= 1.73 AND wasted)
                / NULLIF(COUNT(*) FILTER (WHERE cart_price <= 1.73), 0), 2) AS cheap_waste_pct,
    ROUND(100.0 * COUNT(*) FILTER (WHERE cart_price >  5.56 AND wasted)
                / NULLIF(COUNT(*) FILTER (WHERE cart_price >  5.56), 0), 2) AS pricey_waste_pct,
    ROUND((1.0 * COUNT(*) FILTER (WHERE cart_price <= 1.73 AND wasted)
               / NULLIF(COUNT(*) FILTER (WHERE cart_price <= 1.73), 0))
        / NULLIF(1.0 * COUNT(*) FILTER (WHERE cart_price > 5.56 AND wasted)
               / NULLIF(COUNT(*) FILTER (WHERE cart_price > 5.56), 0), 0), 2) AS ratio
FROM x
GROUP BY 1, 2
ORDER BY 1, 2;

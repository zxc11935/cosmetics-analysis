-- =====================================================================
-- 05. 탐색: '빼기' 기록은 무엇인가                    (절차 5단계 이전 탐색)
-- 왜: 뭔가를 산 사람의 장바구니에는 상품이 거의 남지 않았다(04 파일 4-4).
--     그 이유가 시스템이 자동으로 비워서인지, 손님이 직접 정리해서인지에 따라
--     '뺐음'을 "안 사기로 한 결정"으로 읽어도 되는지가 달라져서.
-- 결과: 정의서 M5, M6
-- =====================================================================


-- ---------------------------------------------------------------------
-- 5-1. 뺀 순간과 가장 가까운 구매는 몇 초 차이인가          (정의서 M6)
-- 왜: 결제하면 시스템이 장바구니를 자동으로 비우는 구조라면,
--     빼기와 구매가 거의 같은 순간에 몰려 있을 거라서.
-- 결과:
--   5초 이내 52 (0.0%) / 1분 이내 2,038 (0.2%) / 1시간 이내 132,221 (12.0%)
--   하루 이내 86,370 (7.9%) / 앞뒤 하루 안에 구매 없음 877,953 (79.9%)
--   → 결제할 때 자동으로 비우는 구조는 아님.
--     뺀 것의 80%는 앞뒤 하루 동안 아무것도 안 산 손님이 뺀 것.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH r AS (
    SELECT o.user_id, o.product_id,
        (SELECT MIN(x.event_time) FROM cosmetics.removes x
         WHERE x.user_id = o.user_id AND x.product_id = o.product_id
           AND x.event_time >= o.cart_time
           AND x.event_time <  o.cart_time + INTERVAL '7 days') AS remove_time
    FROM cosmetics.cart_outcomes o
    WHERE o.outcome = '3_뺐음'
),
g AS (
    SELECT r.*,
        (SELECT MIN(ABS(EXTRACT(EPOCH FROM (p.event_time - r.remove_time))))
         FROM cosmetics.purchases p
         WHERE p.user_id = r.user_id
           AND p.event_time BETWEEN r.remove_time - INTERVAL '1 day'
                                AND r.remove_time + INTERVAL '1 day') AS gap_sec
    FROM r
)
SELECT
    CASE WHEN gap_sec IS NULL  THEN '5_앞뒤 하루 안에 구매 없음'
         WHEN gap_sec <= 5     THEN '1_5초 이내'
         WHEN gap_sec <= 60    THEN '2_1분 이내'
         WHEN gap_sec <= 3600  THEN '3_1시간 이내'
         ELSE                       '4_하루 이내'
    END                                                AS gap,
    COUNT(*)                                           AS pairs,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 1) AS pct
FROM g
GROUP BY 1
ORDER BY 1;


-- ---------------------------------------------------------------------
-- 5-2. 하나씩 뺐나, 한꺼번에 비웠나                        (정의서 M5)
-- 왜: '빼기' 기록이 손님이 상품마다 내린 결정인지,
--     비우기 버튼처럼 한 번에 여러 개가 빠진 건지 가리려고.
--     정확히 같은 초만 묶으면 시스템이 1~2초에 걸쳐 지우는 경우를 놓친다는
--     내 판단에 따라, 0초·2초·5초 세 기준으로 묶어 비교했다.
-- 묶는 방법: 손님마다 빼기를 시간순으로 놓고, 바로 앞 빼기와 간격이 기준 이하면 같은 동작으로 잇는다.
--     같은 초에 여러 줄이 찍힌 경우에도 묶음이 하나로 정해지도록, (손님, 상품, 시각)이 같은 줄은 먼저
--     하나로 합치고(완전 중복은 같은 기록) 간격과 묶음 번호를 같은 순서(시각, 상품 번호)로 잰다.
-- 결과:
--   기준   빼기 동작    빠진 상품    2개 이상 동작 비율   11개 이상
--   0초    2,820,853    2,985,673    10.0%                0.5%
--   2초    1,907,569    2,715,666    42.0%                8.8%
--   5초    1,593,823    2,695,627    56.0%                13.3%
--   → 기준을 2초로 넓히면 몰아서 빼기가 크게 늘어남. 절반 안팎이 몰아서 빼기.
--     빠진 상품 수가 기준마다 다른 것은 같은 상품이 몇 초 안에 반복해 빠졌다는 흔적.
--     0초 → 2초로 넓힐 때 줄어든 2,985,673 − 2,715,666 = 270,007이 "2초 안팎 반복 빼기"(정의서 4-1).
--   확인: 0초 기준 동작 수 2,820,853은 손님별로 서로 다른 초의 수와 같다(같은 초는 한 동작).
--         원본 CSV에서 Python으로 다시 계산해도 같다(python/V3_몰아빼기_다시계산.py).
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH r AS (
    -- (손님, 상품, 시각)이 같은 줄은 하나로. 그래야 아래 두 창의 줄 순서가 하나로 정해진다
    SELECT DISTINCT user_id, product_id, event_time
    FROM cosmetics.removes
),
g AS (
    SELECT user_id, product_id, event_time,
           EXTRACT(EPOCH FROM event_time
               - LAG(event_time) OVER (PARTITION BY user_id ORDER BY event_time, product_id)) AS gap_sec
    FROM r
),
b AS (
    SELECT user_id, product_id,
        SUM(CASE WHEN gap_sec IS NULL OR gap_sec > 0 THEN 1 ELSE 0 END) OVER w AS burst_0s,
        SUM(CASE WHEN gap_sec IS NULL OR gap_sec > 2 THEN 1 ELSE 0 END) OVER w AS burst_2s,
        SUM(CASE WHEN gap_sec IS NULL OR gap_sec > 5 THEN 1 ELSE 0 END) OVER w AS burst_5s
    FROM g
    WINDOW w AS (PARTITION BY user_id ORDER BY event_time, product_id
                 ROWS UNBOUNDED PRECEDING)
),
sizes AS (
    SELECT '0초' AS rule, COUNT(DISTINCT product_id) AS n_items FROM b GROUP BY user_id, burst_0s
    UNION ALL
    SELECT '2초',          COUNT(DISTINCT product_id)            FROM b GROUP BY user_id, burst_2s
    UNION ALL
    SELECT '5초',          COUNT(DISTINCT product_id)            FROM b GROUP BY user_id, burst_5s
)
SELECT
    rule,
    COUNT(*)                                                                   AS actions,
    SUM(n_items)                                                               AS items_removed,
    ROUND(100.0 * SUM(n_items) FILTER (WHERE n_items >= 2)  / SUM(n_items), 1) AS pct_multi,
    ROUND(100.0 * SUM(n_items) FILTER (WHERE n_items >= 11) / SUM(n_items), 1) AS pct_11plus
FROM sizes
GROUP BY rule
ORDER BY rule;

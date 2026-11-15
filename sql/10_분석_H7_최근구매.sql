-- =====================================================================
-- 10. 분석 순서 3: H7 최근 구매 경험                   (절차 5단계)
-- 왜: 담기 전 30일 안에 이 몰에서 산 적이 있는 손님과 없는 손님이
--     "어차피 스스로 살 비율(낭비율)"이 다른지 보려고.
--     CRM에서 가장 흔하게 쓰는 나누기라, 이 몰에서도 통하는지 확인했다.
-- 결과: 2.35배 차이, 4개 달 모두 같은 방향 → 세 조건 충족.
--       H6(돌아옴)과 겹치지 않는 별개의 신호(10-2) → 채택. H6과 합쳐 4칸으로 나눈다.
-- =====================================================================


-- ---------------------------------------------------------------------
-- 10-1. 최근 구매 있음 vs 없음, 전체와 달별
-- 왜: 세 조건(1.2배 이상, 5% 이상, 달마다 같은 방향)을 한 번에 보려고.
--     담기 전 30일을 볼 수 있게 2019-11-01 이후에 담은 쌍만 썼다.
--     담기 '전'의 구매만 봐서 미래 정보가 섞이지 않게 했다.
-- 결과:
--   달        대기 쌍     최근 구매 비중   있음 낭비율   없음 낭비율   배수
--   2019-11   493,298     17.1%            16.41%        6.91%         2.38
--   2019-12   360,724     17.8%            13.12%        5.39%         2.44
--   2020-01   446,032     14.8%            14.97%        6.74%         2.22
--   2020-02   315,198     18.6%            13.30%        5.32%         2.50
--   전체      1,615,252   16.9%            14.63%        6.22%         2.35
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH p AS (
    SELECT t.user_id, t.cart_time,
           t.cart_time + INTERVAL '48 hours'                    AS send_time,
           LEAST(t.first_same, t.first_similar)                 AS first_buy,
           LEAST(t.first_same, t.first_similar, t.first_remove) AS first_resolved
    FROM cosmetics.cart_times t
    WHERE t.cart_time >= '2019-11-01 00:00:00+00'
),
pending AS (
    SELECT p.*,
        to_char(p.cart_time AT TIME ZONE 'UTC', 'YYYY-MM') AS cart_month,
        EXISTS (SELECT 1 FROM cosmetics.purchases b
                WHERE b.user_id = p.user_id
                  AND b.event_time >= p.cart_time - INTERVAL '30 days'
                  AND b.event_time <  p.cart_time)          AS bought_before,
        (p.first_buy < p.send_time + INTERVAL '7 days')     AS wasted
    FROM p
    WHERE p.first_resolved IS NULL OR p.first_resolved >= p.send_time
),
s AS (
    SELECT cart_month,
        COUNT(*) FILTER (WHERE bought_before)                AS buyer_n,
        COUNT(*) FILTER (WHERE bought_before AND wasted)     AS buyer_wasted,
        COUNT(*) FILTER (WHERE NOT bought_before)            AS other_n,
        COUNT(*) FILTER (WHERE NOT bought_before AND wasted) AS other_wasted
    FROM pending
    GROUP BY ROLLUP (cart_month)
)
SELECT
    COALESCE(cart_month, '전체')                                   AS cart_month,
    buyer_n + other_n                                              AS pending,
    ROUND(100.0 * buyer_n / (buyer_n + other_n), 1)                AS buyer_share,
    ROUND(100.0 * buyer_wasted / NULLIF(buyer_n, 0), 2)            AS buyer_waste_pct,
    ROUND(100.0 * other_wasted / NULLIF(other_n, 0), 2)            AS other_waste_pct,
    ROUND((1.0 * buyer_wasted / NULLIF(buyer_n, 0))
        / NULLIF(1.0 * other_wasted / NULLIF(other_n, 0), 0), 2)   AS ratio
FROM s
ORDER BY cart_month;


-- ---------------------------------------------------------------------
-- 10-2. H6과 겹치는지
-- 왜: 최근에 산 손님은 48시간 안에 돌아올 가능성도 높아서,
--     H7이 H6(돌아옴)을 다른 이름으로 다시 센 것일 수 있었다.
--     같은 H6 그룹 안에서도 최근 구매 여부로 낭비율이 갈리는지 보려고.
-- 결과:
--   H6          H7               대기 쌍   비중    낭비율
--   돌아옴      최근 구매 있음   135,252   8.4%    17.72%
--   돌아옴      없음             501,215   31.1%    9.78%
--   안 돌아옴   최근 구매 있음   137,759   8.5%    11.58%
--   안 돌아옴   없음             839,816   52.0%    4.10%
--   → 돌아옴 안에서 1.81배, 안 돌아옴 안에서 2.82배. 네 칸 모두 5% 이상.
--     H7은 H6과 별개의 신호 → 채택, 4칸으로 나눈다.
--     합계 1,614,042 = 10-1 전체 1,615,252에서 접속이 빈 1,210쌍 제외.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH x AS (
    SELECT (h.reviewed OR h.returned) AS came_back,
           h.wasted,
           EXISTS (SELECT 1 FROM cosmetics.purchases b
                   WHERE b.user_id = h.user_id
                     AND b.event_time >= h.cart_time - INTERVAL '30 days'
                     AND b.event_time <  h.cart_time) AS bought_before
    FROM cosmetics.h6_pairs h
    WHERE h.cart_time >= '2019-11-01 00:00:00+00'
)
SELECT
    CASE WHEN came_back     THEN '1_돌아옴'       ELSE '2_안 돌아옴' END AS h6,
    CASE WHEN bought_before THEN '1_최근 구매 있음' ELSE '2_없음'     END AS h7,
    COUNT(*)                                                    AS pending,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 1)          AS share_pct,
    ROUND(100.0 * COUNT(*) FILTER (WHERE wasted) / COUNT(*), 2) AS waste_pct
FROM x
GROUP BY 1, 2
ORDER BY 1, 2;

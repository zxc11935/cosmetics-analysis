-- =====================================================================
-- 19. 점검 I2: 빼기의 뜻                              (6단계 전 점검)
-- 왜: 알림 계산은 "처음 뺀 순간 끝난 상품"으로 본다. 이 가정이 맞는지
--     (자동 만료·수량 변경·다시 담기가 아닌지), 그리고 H3에 적어 두고 안 한
--     "발송 시점 기준 재확인"을 하려고. 판단 기준은 결과 전에 docs/05에 적었다.
-- 결과 요약: 뺀 상품은 그 상품을 다시 안 사고(1.26% vs 대기 쌍 5.06%)
--     같은 카테고리 다른 상품으로 갈아탄다(6.32% vs 2.43%).
--     → 뺀 상품 제외는 유지, 이유를 "갈아탄다"로 바꿈. 자동 만료 흔적 없음.
--     다시 담은 뺀 쌍(6.0%)은 기준(10%) 미만이라 한계로 기록.
-- 실행일: 2026-11-07
-- =====================================================================


-- ---------------------------------------------------------------------
-- 19-1. 48시간 시점의 뺀 쌍 vs 대기 쌍, 그 뒤 7일 안 구매
-- 왜: 뺀 쌍을 대기 쌍과 같은 잣대(D1 낭비 정의)로 비교하고,
--     뺀 뒤 48시간 전에 다시 담았는지로 나눠 보려고.
-- 결과:
--   무리      다시 담음   쌍          비중     7일 안 구매   비율
--   대기 쌍   -           2,106,808   100.0%   157,683       7.48%  (D1과 같음)
--   뺀 쌍     아니오      885,337     94.0%    63,922        7.22%
--   뺀 쌍     예          56,509      6.0%     7,456         13.19%
--   → 뺀 쌍 전체 7.58%로 대기 쌍보다 낮지 않음. 같은 상품/같은 카테고리를 나눠 봐야 해서 19-2.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH base AS (
    SELECT t.user_id, t.product_id, t.cart_time, t.first_remove,
           t.cart_time + INTERVAL '48 hours'                      AS send_time,
           LEAST(t.first_same, t.first_similar)                   AS first_buy,
           LEAST(t.first_same, t.first_similar, t.first_remove)   AS first_resolved
    FROM cosmetics.cart_times t
),
g AS (
    SELECT b.*,
           CASE
             WHEN b.first_resolved IS NULL OR b.first_resolved >= b.send_time
                  THEN '1_대기 쌍'
             WHEN b.first_remove < b.send_time
                  AND (b.first_buy IS NULL OR b.first_buy >= b.send_time)
                  THEN '2_뺀 쌍'
           END AS grp
    FROM base b
),
r AS (
    SELECT g.*,
           CASE WHEN g.grp = '2_뺀 쌍' THEN
                EXISTS (SELECT 1 FROM cosmetics.carts c
                        WHERE c.user_id    = g.user_id
                          AND c.product_id = g.product_id
                          AND c.event_time >  g.first_remove
                          AND c.event_time <  g.send_time)
           END AS recarted
    FROM g
    WHERE g.grp IS NOT NULL
)
SELECT
    grp,
    recarted,
    COUNT(*)                                                         AS pairs,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (PARTITION BY grp), 1) AS share_in_grp_pct,
    COUNT(*) FILTER (WHERE first_buy < send_time + INTERVAL '7 days') AS bought_7d,
    ROUND(100.0 * COUNT(*) FILTER (WHERE first_buy < send_time + INTERVAL '7 days')
                / COUNT(*), 2)                                       AS bought_7d_pct
FROM r
GROUP BY grp, recarted
ORDER BY grp, recarted;


-- ---------------------------------------------------------------------
-- 19-2. 7일 안 구매를 같은 상품 / 같은 카테고리 다른 상품만으로 나누기
-- 왜: "A 대신 B를 샀다"(A는 떠남)와 "A를 뺐는데 A를 샀다"(빼기가 떠남이 아님)를
--     가르려고. 추가 기준(결과 전): 뺀 쌍의 같은 상품 구매율이 대기 쌍의 절반 이하면
--     규칙 유지·이유 수정, 넘으면 빼기를 끝으로 치지 않고 다시 계산.
-- 결과:
--   무리      다시 담음   같은 상품   같은 카테고리만
--   대기 쌍   -           5.06%       2.43%
--   뺀 쌍     아니오      0.84%       6.38%
--   뺀 쌍     예          7.92%       5.27%
--   (뺀 쌍 전체 941,846쌍: 같은 상품 11,880쌍 1.26%, 같은 카테고리만 59,498쌍 6.32%)
--   → 같은 상품 1.26%는 대기 쌍 5.06%의 약 4분의 1 → 규칙 유지, 이유 수정.
--     다시 안 담은 뺀 쌍의 같은 상품 0.84% → 수량 변경 의심 약함.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH base AS (
    SELECT t.user_id, t.product_id, t.cart_time, t.first_remove,
           t.first_same, t.first_similar,
           t.cart_time + INTERVAL '48 hours'                      AS send_time,
           LEAST(t.first_same, t.first_similar)                   AS first_buy,
           LEAST(t.first_same, t.first_similar, t.first_remove)   AS first_resolved
    FROM cosmetics.cart_times t
),
g AS (
    SELECT b.*,
           CASE
             WHEN b.first_resolved IS NULL OR b.first_resolved >= b.send_time
                  THEN '1_대기 쌍'
             WHEN b.first_remove < b.send_time
                  AND (b.first_buy IS NULL OR b.first_buy >= b.send_time)
                  THEN '2_뺀 쌍'
           END AS grp
    FROM base b
),
r AS (
    SELECT g.*,
           CASE WHEN g.grp = '2_뺀 쌍' THEN
                EXISTS (SELECT 1 FROM cosmetics.carts c
                        WHERE c.user_id    = g.user_id
                          AND c.product_id = g.product_id
                          AND c.event_time >  g.first_remove
                          AND c.event_time <  g.send_time)
           END AS recarted
    FROM g
    WHERE g.grp IS NOT NULL
)
SELECT
    grp,
    recarted,
    COUNT(*) AS pairs,
    ROUND(100.0 * COUNT(*) FILTER (
        WHERE first_same < send_time + INTERVAL '7 days') / COUNT(*), 2)        AS same_7d_pct,
    ROUND(100.0 * COUNT(*) FILTER (
        WHERE (first_same IS NULL OR first_same >= send_time + INTERVAL '7 days')
          AND first_similar < send_time + INTERVAL '7 days') / COUNT(*), 2)     AS similar_only_7d_pct
FROM r
GROUP BY grp, recarted
ORDER BY grp, recarted;


-- ---------------------------------------------------------------------
-- 19-3. 자동 만료: 담은 뒤 처음 빼기까지 시간(1시간 단위)에서 튀는 구간
-- 왜: 장바구니가 정해진 시간 뒤 자동으로 비워지면 그 시간에 빼기가 몰린다.
--     기준(결과 전): 앞뒤 2시간 평균의 3배 이상 튀는 구간이 48시간 뒤에 있으면 의심.
-- 결과(튀는 정도 상위):
--   239시간 2.44 / 238시간 1.65 → 10일(240시간) 끝이라 뒤 칸이 없어 평균이 낮게 잡힌 착시
--   그 밖 최대 1.34(192·120시간). 23·47·71·96·120·143·167·191시간 근처가 1.2~1.3배
--   → 3배 넘는 구간 없음: 자동 만료 흔적 없음.
--     하루(24시간) 간격으로 조금씩 높은 건 손님이 같은 시간대에 다시 오는 생활 리듬으로 보임(추정).
-- ※ 끝 칸(237시간 이후)은 비교할 이웃이 모자라므로 다시 돌린다면 WHERE에 hr <= 237도 넣는다.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH h AS (
    SELECT FLOOR(EXTRACT(EPOCH FROM (first_remove - cart_time)) / 3600)::int AS hr,
           COUNT(*) AS n
    FROM cosmetics.cart_times
    WHERE first_remove IS NOT NULL
    GROUP BY 1
),
s AS (
    SELECT hr, n,
           (COALESCE(LAG(n, 2) OVER w, 0) + COALESCE(LAG(n, 1) OVER w, 0)
          + COALESCE(LEAD(n, 1) OVER w, 0) + COALESCE(LEAD(n, 2) OVER w, 0)) / 4.0 AS nb_avg
    FROM h
    WINDOW w AS (ORDER BY hr)
)
SELECT hr, n, ROUND(nb_avg, 1) AS nb_avg,
       ROUND(n / NULLIF(nb_avg, 0), 2) AS spike_ratio
FROM s
WHERE hr >= 3
ORDER BY spike_ratio DESC
LIMIT 15;

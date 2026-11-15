-- =====================================================================
-- 14. 최종 그룹: 신호 개수 3등급 확인                  (절차 5단계)
-- 왜: H6(돌아옴)·H7(최근 구매)·H10(가격)을 다 쪼개면 그룹이 너무 많고 작아져서
--     A/B 테스트를 할 수 없다. 두 신호의 개수로 3등급을 만들고 가격은 보조로 돌렸다.
--     결과를 보고 정한 결정이라, 미리 적은 확인 규칙(순서·달별·크기)을 통과해야 확정.
-- 결과: 세 조건 모두 통과 → 3등급 확정.
-- =====================================================================


-- ---------------------------------------------------------------------
-- 14-1. 3등급의 비중·낭비율, 전체와 달별 (등급 안 가격 차이는 기록용)
-- 왜: 등급 순서(높음 > 중간 > 낮음)가 전체와 4개 달 모두에서 유지되는지,
--     등급이 모두 5% 이상인지 보려고.
-- 결과:
--   달      등급   대기 쌍   비중    낭비율   싼 상품   나머지
--   2019-11 높음   41,291    8.4%    19.91%   20.92%    19.43%
--   2019-11 중간   195,290   39.6%   11.20%   12.70%    10.57%
--   2019-11 낮음   256,434   52.0%    4.67%    5.10%     4.52%
--   2019-12 높음   29,974    8.3%    16.24%   20.93%    14.26%
--   2019-12 중간   142,108   39.4%    9.08%   11.21%     8.24%
--   2019-12 낮음   188,347   52.3%    3.50%    3.89%     3.37%
--   2020-01 높음   33,735    7.6%    17.82%   19.97%    16.99%
--   2020-01 중간   174,562   39.2%   10.79%   12.51%    10.22%
--   2020-01 낮음   237,311   53.3%    4.48%    5.20%     4.28%
--   2020-02 높음   30,252    9.6%    16.10%   17.62%    17.33%
--   2020-02 중간   127,014   40.3%    8.94%   10.30%     9.21%
--   2020-02 낮음   157,724   50.1%    3.31%    4.44%     3.04%
--   전체    높음   135,252   8.4%    17.72%   20.03%    17.18%
--   전체    중간   638,974   39.6%   10.17%   11.85%     9.69%
--   전체    낮음   839,816   52.0%    4.10%    4.73%     3.92%
--   → 합계 1,614,042 (H6 × H7 네 칸과 같은 집합).
--     전체 1.74배·2.48배, 4개 달 모두 같은 순서, 가장 작은 등급 7.6% → 통과.
--     등급 안 가격 차이는 1.17~1.22배이고 달마다 흔들림(높음: 12월 1.47배, 2월 1.02배)
--     → 가격을 그룹 기준에서 뺀 판단이 맞았음.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH x AS (
    SELECT to_char(h.cart_time AT TIME ZONE 'UTC', 'YYYY-MM') AS cart_month,
           h.wasted,
           f.cart_price,
           (h.reviewed OR h.returned)::int
         + (EXISTS (SELECT 1 FROM cosmetics.purchases b
                    WHERE b.user_id = h.user_id
                      AND b.event_time >= h.cart_time - INTERVAL '30 days'
                      AND b.event_time <  h.cart_time))::int AS signals
    FROM cosmetics.h6_pairs h
    JOIN cosmetics.cart_first f USING (user_id, product_id)
    WHERE h.cart_time >= '2019-11-01 00:00:00+00'
),
t AS (
    SELECT cart_month, wasted, cart_price,
           CASE signals WHEN 2 THEN '1_높음'
                        WHEN 1 THEN '2_중간'
                        ELSE        '3_낮음' END AS tier
    FROM x
)
SELECT
    COALESCE(cart_month, '전체')                                          AS cart_month,
    tier,
    COUNT(*)                                                              AS pending,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (PARTITION BY cart_month), 1) AS share_pct,
    ROUND(100.0 * COUNT(*) FILTER (WHERE wasted) / COUNT(*), 2)           AS waste_pct,
    ROUND(100.0 * COUNT(*) FILTER (WHERE wasted AND cart_price > 0 AND cart_price <= 1.73)
                / NULLIF(COUNT(*) FILTER (WHERE cart_price > 0 AND cart_price <= 1.73), 0), 2) AS cheap_waste_pct,
    ROUND(100.0 * COUNT(*) FILTER (WHERE wasted AND cart_price > 1.73)
                / NULLIF(COUNT(*) FILTER (WHERE cart_price > 1.73), 0), 2)                    AS rest_waste_pct
FROM t
GROUP BY ROLLUP (cart_month), tier
ORDER BY cart_month, tier;

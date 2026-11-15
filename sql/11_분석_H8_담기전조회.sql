-- =====================================================================
-- 11. 분석 순서 4: H8 담기 전 조회 횟수                (절차 5단계)
-- 왜: 많이 보고 고민한 끝에 담은 상품과 한 번 보고 담은 상품이
--     "어차피 스스로 살 비율(낭비율)"이 다른지 보려고.
-- 결과: 채택 안 함. 정의서 H8 참고.
-- =====================================================================


-- ---------------------------------------------------------------------
-- 11-1. 담기 전 7일 조회 횟수별 비중과 낭비율
-- 왜: 담기 전 7일을 끝까지 볼 수 있게 2019-10-08 이후에 담은 쌍만 썼다.
--     담기 '전' 조회만 세서 미래 정보가 섞이지 않게 했다.
-- 결과:
--   조회 횟수    대기 쌍     비중    낭비율
--   0회          1,625,237   82.9%   7.41%
--   1회          290,918     14.8%   8.73%
--   2~3회        41,196      2.1%    8.97%  (95% 신뢰구간 ±0.28%p)
--   4회 이상     3,563       0.2%    10.38% (±1.00%p)
--   → 2~3회·4회 이상은 5% 미만이라 1회와 합침(1회 이상 17.1%, 낭비율 약 8.78%).
--     0회와 약 1.18배 차이로 1.2배 기준 미달 → 채택 안 함.
--     담은 상품의 82.9%는 담기 전 7일 동안 그 상품 조회 기록이 없음(원인 미확인).
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH p AS (
    SELECT t.user_id, t.product_id, t.cart_time,
           t.cart_time + INTERVAL '48 hours'                    AS send_time,
           LEAST(t.first_same, t.first_similar)                 AS first_buy,
           LEAST(t.first_same, t.first_similar, t.first_remove) AS first_resolved
    FROM cosmetics.cart_times t
    WHERE t.cart_time >= '2019-10-08 00:00:00+00'
),
pending AS (
    SELECT p.*,
        (SELECT COUNT(*) FROM cosmetics.views v
         WHERE v.user_id = p.user_id AND v.product_id = p.product_id
           AND v.event_time >= p.cart_time - INTERVAL '7 days'
           AND v.event_time <  p.cart_time)              AS views_before,
        (p.first_buy < p.send_time + INTERVAL '7 days')  AS wasted
    FROM p
    WHERE p.first_resolved IS NULL OR p.first_resolved >= p.send_time
)
SELECT
    CASE WHEN views_before = 0 THEN '1_0회'
         WHEN views_before = 1 THEN '2_1회'
         WHEN views_before <= 3 THEN '3_2~3회'
         ELSE                        '4_4회 이상' END            AS grp,
    COUNT(*)                                                    AS pending,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 1)          AS share_pct,
    ROUND(100.0 * COUNT(*) FILTER (WHERE wasted) / COUNT(*), 2) AS waste_pct
FROM pending
GROUP BY 1
ORDER BY 1;

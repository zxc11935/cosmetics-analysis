-- =====================================================================
-- 15. 분석 순서 7: H11 장바구니 없이 바로 산 구매의 비중   (절차 5단계)
-- 왜: 장바구니 알림으로는 아예 닿을 수 없는 구매(담기 없이 산 구매)가
--     얼마나 되는지 보고서에 맥락으로 적으려고. 결정에는 쓰지 않는다.
-- 결과: 전체 7.6% → 구매의 92.4%는 장바구니를 거친다.
-- =====================================================================


-- ---------------------------------------------------------------------
-- 15-1. 구매(손님 × 상품, 처음 산 시각) 중 그 전에 담은 적이 없는 비중
-- 왜: 담기 기록을 시점별로 찾으려면 새 테이블이 필요해서, 처음 담은 시각(cart_first)으로
--     "산 시각 이전에 한 번이라도 담았나"를 봤다(정의서 H11, 결과 보기 전에 바꿈).
--     10월 초는 데이터 시작 전 담기가 안 보여서 첫 주를 뺐다.
-- 결과:
--   달        구매         담기 없이 산 구매   비율   한 번도 안 담음
--   2019-10   183,750      17,832              9.7%   16,777
--   2019-11   310,291      24,480              7.9%   23,525
--   2019-12   202,474      12,702              6.3%   12,295
--   2020-01   247,561      17,207              7.0%   16,642
--   2020-02   226,183      16,253              7.2%   16,005
--   전체      1,170,259    88,474              7.6%   85,244
--   → 담기 없이 산 구매의 96%는 한 번도 안 담은 상품. 산 뒤에 담은 경우는 3,230건.
--     10월이 높은 건 데이터 시작 전 담기가 안 보이는 영향일 수 있음(미확인).
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH fp AS (
    SELECT user_id, product_id, MIN(event_time) AS buy_time
    FROM cosmetics.purchases
    GROUP BY user_id, product_id
)
SELECT
    COALESCE(to_char(fp.buy_time AT TIME ZONE 'UTC', 'YYYY-MM'), '전체') AS buy_month,
    COUNT(*)                                                         AS purchase_pairs,
    COUNT(*) FILTER (WHERE c.cart_time IS NULL
                        OR c.cart_time > fp.buy_time)                AS no_cart_before,
    ROUND(100.0 * COUNT(*) FILTER (WHERE c.cart_time IS NULL
                                      OR c.cart_time > fp.buy_time)
                / COUNT(*), 1)                                       AS no_cart_pct,
    COUNT(*) FILTER (WHERE c.cart_time IS NULL)                      AS never_carted
FROM fp
LEFT JOIN cosmetics.cart_first c USING (user_id, product_id)
WHERE fp.buy_time >= '2019-10-08 00:00:00+00'
GROUP BY ROLLUP (to_char(fp.buy_time AT TIME ZONE 'UTC', 'YYYY-MM'))
ORDER BY 1;

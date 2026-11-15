-- =====================================================================
-- 02. 품질 점검                                      (절차 3단계)
-- 왜: 분석 결과를 믿을 수 있으려면, 분석 전에 데이터에 빈 값·이상한 값·
--     중복이 얼마나 있는지 알아야 해서.
-- 결과와 처리 규칙: 정의서 4-1
-- ※ '빼기' 기록의 성격 확인은 05 파일에 있다.
-- =====================================================================


-- ---------------------------------------------------------------------
-- 2-1. 달별 빈 값과 이상한 가격
-- 왜: 빈 값과 0원·음수 가격이 얼마나 되는지, 특정 달만 튀는지 보려고.
--     빈 값이 NULL과 빈 글자('')로 섞여 들어갔는지도 함께 확인하려고.
-- 결과:
--              행 수      category_code NULL  brand NULL  brand ''  session NULL  가격 0 이하
--   2019-Oct  4,102,283   4,034,806           1,659,261   0         637           6,086
--   2019-Nov  4,635,837   4,560,089           1,986,029   0         813           11,642
--   2019-Dec  3,533,286   3,474,821           1,510,289   0         779           7,607
--   2020-Jan  4,264,752   4,190,033           1,775,630   0         1,314         7,662
--   2020-Feb  4,156,682   4,079,497           1,825,908   0         1,055         71,291
--   → 빈 글자 없음(전부 NULL). 카테고리 이름은 달마다 약 98% 비어 있음.
--     2월만 가격 0 이하가 다른 달의 약 10배(원인 미확인).
-- ---------------------------------------------------------------------
SELECT
    source_file,
    COUNT(*)                                          AS n,
    COUNT(*) FILTER (WHERE category_code IS NULL)     AS category_code_null,
    COUNT(*) FILTER (WHERE brand IS NULL)             AS brand_null,
    COUNT(*) FILTER (WHERE brand = '')                AS brand_empty_text,
    COUNT(*) FILTER (WHERE user_session IS NULL)      AS session_null,
    COUNT(*) FILTER (WHERE price <= 0)                AS price_zero_or_neg
FROM cosmetics.events_raw
GROUP BY source_file
ORDER BY MIN(event_time);


-- ---------------------------------------------------------------------
-- 2-2. 완전 중복
-- 왜: 같은 기록이 두 번 이상 들어 있으면 건수가 부풀려지니까,
--     행동별로 얼마나 되는지 보려고.
-- 결과:
--   event_type        중복 묶음   군더더기 행
--   remove_from_cart  953,388     991,820
--   cart              90,502      115,342
--   view              969         1,031
--   purchase          903         905
--   → 구매·조회는 무시할 수준. 빼기는 많음(원인 미확인).
--     원본은 그대로 두고, 건수로 세는 지표에서만 1건으로 센다.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH d AS (
    SELECT event_time, event_type, product_id, user_id, user_session, price,
           COUNT(*) AS n
    FROM cosmetics.events_raw
    GROUP BY event_time, event_type, product_id, user_id, user_session, price
    HAVING COUNT(*) > 1
)
SELECT
    event_type,
    COUNT(*)     AS dup_groups,
    SUM(n - 1)   AS extra_rows
FROM d
GROUP BY event_type
ORDER BY extra_rows DESC;

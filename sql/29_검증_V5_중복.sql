-- =====================================================================
-- 29. 검증 V5: 똑같이 두 번 찍힌 기록(완전 중복)이 숫자를 부풀렸나        (6단계 검증)
-- 왜: 원본에는 시각·행동·상품·손님·접속·가격이 모두 같은 행이 있다(sql/02 2-2:
--     빼기 991,820 / 담기 115,342 / 조회 1,031 / 구매 905행이 군더더기).
--     결론 ①~⑤는 '처음 시각', '있다·없다', '서로 다른 상품 수'로만 세서 중복이 있어도 값이
--     같다(MIN·EXISTS·COUNT DISTINCT는 같은 행이 두 번 있어도 결과가 같다).
--     그래서 이 파일은 **행 수를 그대로 센 숫자**만 중복 제거 전과 후로 다시 계산한다.
-- 통과 기준은 결과 전에 정의서 9-2(V5)에 적었다.
-- 실행일: 2026-11-09
-- =====================================================================


-- ---------------------------------------------------------------------
-- 29-1. 파일·행동별 행 수: 원본 vs 중복 제거 (가격 0 이하 행 포함)
-- 왜: ① 인용 금지 숫자 "12월 담기 100번당 빼기 약 72번"(664,655 ÷ 927,124)을 다시 계산하고
--     ② 2월 0원 급증(담기 43,423 / 빼기 22,597행, sql/21)이 중복 때문인지 보려고.
--     완전 중복의 기준은 sql/02 2-2와 같은 여섯 칸이다.
-- 결과(빼기: 원본 → 중복 제거, 담기 100번당 빼기):
--   2019-10  762,110 → 577,579 (24.2%)  61.8 → 48.0
--   2019-11  925,481 → 701,250 (24.2%)  70.6 → 54.4
--   2019-12  664,655 → 496,498 (25.3%)  71.7 → 54.5   ← 인용 금지였던 72번은 54번
--   2020-01  815,024 → 609,884 (25.2%)  71.0 → 54.0
--   2020-02  812,409 → 602,648 (25.8%)  70.7 → 53.9
-- 결과(담기: 원본 → 중복 제거): 10월 1,232,385 → 1,204,218 / 11월 1,311,807 → 1,289,632
--   12월 927,124 → 911,641 / 1월 1,148,323 → 1,128,662 / 2월 1,148,694 → 1,118,838
--   → 빼기 중복 합계 991,820, 담기 115,342로 sql/02와 같음(확인 통과). 조회·구매 중복은 0.0~0.1%.
--     2월 0원: 담기 43,423 → 31,442, 빼기 22,599 → 17,138. 중복을 지워도 2월만 튐.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH d AS (
    -- 여섯 칸이 모두 같은 행을 한 묶음으로 만든다. n = 그 묶음의 행 수
    SELECT source_file, event_type, price, COUNT(*) AS n
    FROM cosmetics.events_raw
    GROUP BY source_file, event_time, event_type, product_id, user_id, user_session, price
)
SELECT source_file, event_type,
       SUM(n)                                   AS raw_rows,
       COUNT(*)                                 AS dedup_rows,
       ROUND(100.0 * (SUM(n) - COUNT(*)) / SUM(n), 1) AS dup_pct,
       SUM(n)   FILTER (WHERE price <= 0)       AS raw_zero,
       COUNT(*) FILTER (WHERE price <= 0)       AS dedup_zero
FROM d
GROUP BY source_file, event_type
ORDER BY source_file, event_type;


-- ---------------------------------------------------------------------
-- 29-2. 같은 상품이 몇 초 안에 반복해서 빠진 기록: 0초와 1~2초 나누기
-- 왜: 4-1에 "수량 변경이 빼기로 찍히는 구조일 수 있다"고 적었는데,
--     간격 0초(같은 시각)인 반복은 완전 중복일 수 있다. 0초와 1~2초를 나눠서 본다.
--     같은 손님·같은 상품의 빼기를 시간순으로 놓고 바로 앞 빼기와의 간격을 잰다.
--     removes 테이블에는 접속·가격이 없어서, 여기서 0초 반복 = 손님·상품·시각이 같은 빼기다.
-- 결과: 2초 이하 반복 1,258,567 = 0초 994,006 (79%) + 1~2초 264,561. 3~60초 51,655.
--   → 0초 반복은 완전 중복(991,820)과 거의 같다(차이 2,186은 접속·가격이 없어서).
--     4-1의 '2초 안팎 반복 빼기'(270,007, sql/05 5-2)는 (손님, 상품, 시각)이 같은 줄을 먼저 하나로 합친 뒤
--     서로 다른 상품 수로 센 값이라 중복의 영향이 없다.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH g AS (
    SELECT EXTRACT(EPOCH FROM event_time
               - LAG(event_time) OVER (PARTITION BY user_id, product_id ORDER BY event_time)) AS gap_sec
    FROM cosmetics.removes
)
SELECT COUNT(*) FILTER (WHERE gap_sec <= 2)                  AS repeat_le2s_raw,
       COUNT(*) FILTER (WHERE gap_sec = 0)                   AS repeat_0s,
       COUNT(*) FILTER (WHERE gap_sec > 0 AND gap_sec <= 2)  AS repeat_1to2s,
       COUNT(*) FILTER (WHERE gap_sec > 2 AND gap_sec <= 60) AS repeat_3to60s
FROM g;
-- 중복을 지우면 0초 반복은 사라지고, 1~2초 반복 수는 그대로다(간격이 0보다 큰 줄은 바뀌지 않음).


-- ---------------------------------------------------------------------
-- 29-3. H8 담기 전 조회 횟수: 중복 조회를 1번으로 세면
-- 왜: H8은 조회 '횟수'를 센 유일한 가설이라 중복이 결과를 바꿀 수 있는 곳이다.
--     sql/11과 같은 대상·정의에서 COUNT(*)만 '서로 다른 (시각, 접속)' 수로 바꾼다.
--     조회 중복은 1,031행뿐이라 거의 같을 것으로 본다.
-- 결과: 0회 1,625,237 (7.41%) / 1회 290,921 (8.73%) / 2~3회 41,194 (8.97%) / 4회 이상 3,562 (10.39%)
--   → 그룹 크기 변화 1회 +3, 2~3회 -2, 4회 이상 -1. 1.18배로 판정(기각) 같음.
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
        (SELECT COUNT(DISTINCT (v.event_time, v.user_session)) FROM cosmetics.views v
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
-- 비교: sql/11 결과 0회 1,625,237(7.41%) / 1회 290,918(8.73%) / 2~3회 41,196(8.97%) / 4회 이상 3,563(10.38%)


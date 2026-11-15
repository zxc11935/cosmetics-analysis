-- =====================================================================
-- 22. 추가 분석 S12: 첫 장바구니 코호트                 (5단계 추가, 점검 뒤)
-- 왜: 처음 장바구니를 버린 손님이 산 손님보다 그 뒤 덜 돌아오는지 보려고.
--     알림 시간(T)과 등급은 확정이 아니라서, 담았다·샀다 같은 실제 행동만 쓴다.
--     정의와 판단 기준은 결과 전에 docs/05 '추가 분석'에 적었다.
-- 결과 요약: 8주 안에 다시 산 비율 산 손님 13.61% vs 버린 손님 7.08%(11월, 1.92배),
--     10.46% vs 5.32%(12월, 1.97배). 모든 묶음·나누는 기준(1·3·7일)에서 같은 방향
--     → "첫 장바구니를 버린 손님은 덜 돌아온다". 버린 손님의 93~95%는 8주 동안 아무것도 안 산다.
-- 실행일: 2026-11-07
-- =====================================================================


-- ---------------------------------------------------------------------
-- 22-1. 전제 확인: 재구매가 충분한가
-- 왜: 재구매가 너무 적으면 리텐션 분석이 성립하지 않아서(계획서 8절 함정).
--     주문번호가 없어서 서로 다른 날에 산 횟수로 센다.
-- 기준(결과 전): 서로 다른 날 2번 이상 산 손님 10% 이상이면 성립.
-- 결과: 산 손님 110,518 / 2번 이상 22,738(20.6%) / 3번 이상 8.2% / 산 날 수 중앙값 1 → 성립
-- ---------------------------------------------------------------------
WITH d AS (
    SELECT user_id,
           COUNT(DISTINCT (event_time AT TIME ZONE 'UTC')::date) AS buy_days
    FROM cosmetics.purchases
    GROUP BY user_id
)
SELECT
    COUNT(*)                                                        AS buyers,
    COUNT(*) FILTER (WHERE buy_days >= 2)                           AS repeat_buyers,
    ROUND(100.0 * COUNT(*) FILTER (WHERE buy_days >= 2) / COUNT(*), 1) AS repeat_pct,
    ROUND(100.0 * COUNT(*) FILTER (WHERE buy_days >= 3) / COUNT(*), 1) AS three_plus_pct,
    PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY buy_days)           AS median_buy_days
FROM d;


-- ---------------------------------------------------------------------
-- 22-2. 첫 장바구니 코호트
-- 왜: 처음 담은 달로 묶고, 처음 담은 뒤 1·3·7일 안에 샀는지로 나눠,
--     2주째~9주째 주마다 다시 산 비율을 비교하려고.
--     재는 기간은 세 나누는 기준 모두 2~9주째로 고정했다(나누는 기준만 바꿔 보려고).
--     1월 묶음은 데이터 끝 때문에 5주째까지만 본다.
-- 결과 (7일 기준, 4주 누적 / 8주 누적):
--   11월  산 손님 20,657명  9.24% / 13.61%    버린 손님 56,145명  5.42% / 7.08%   (8주 1.92배)
--   12월  산 손님 14,838명  6.36% / 10.46%    버린 손님 42,686명  3.65% / 5.32%   (8주 1.97배)
--   1월   산 손님 12,443명  8.63% / -         버린 손님 39,878명  4.22% / -       (4주 2.04배)
--   1일 기준 8주 1.59~1.65배, 3일 기준 1.73~1.82배 → 모두 같은 방향
--   주별 차이는 시간이 갈수록 벌어짐(11월: 2주째 1.4배 → 9주째 3.1배).
--   버린 손님의 주별 구매가 9주째에도 0.5~0.6%라 8주로 다 담기지 않음.
--   확인: 달 묶음마다 세 기준의 총원이 같음(76,802 / 57,524 / 52,321).
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH fc AS (
    SELECT user_id, MIN(event_time) AS first_cart
    FROM cosmetics.carts
    GROUP BY user_id
),
c AS (
    SELECT user_id, first_cart,
           to_char(first_cart AT TIME ZONE 'UTC', 'YYYY-MM') AS cohort
    FROM fc
    WHERE (first_cart >= '2019-11-01 00:00:00+00' AND first_cart < '2019-12-29 00:00:00+00')
       OR (first_cart >= '2020-01-01 00:00:00+00' AND first_cart < '2020-01-26 00:00:00+00')
),
u AS (
    SELECT c.user_id, c.cohort,
        COALESCE(BOOL_OR(p.event_time < c.first_cart + INTERVAL '1 day'),  false) AS buy_1d,
        COALESCE(BOOL_OR(p.event_time < c.first_cart + INTERVAL '3 days'), false) AS buy_3d,
        COALESCE(BOOL_OR(p.event_time < c.first_cart + INTERVAL '7 days'), false) AS buy_7d,
        COALESCE(BOOL_OR(w.wk = 2), false) AS w2,
        COALESCE(BOOL_OR(w.wk = 3), false) AS w3,
        COALESCE(BOOL_OR(w.wk = 4), false) AS w4,
        COALESCE(BOOL_OR(w.wk = 5), false) AS w5,
        COALESCE(BOOL_OR(w.wk = 6), false) AS w6,
        COALESCE(BOOL_OR(w.wk = 7), false) AS w7,
        COALESCE(BOOL_OR(w.wk = 8), false) AS w8,
        COALESCE(BOOL_OR(w.wk = 9), false) AS w9
    FROM c
    LEFT JOIN cosmetics.purchases p
      ON  p.user_id    = c.user_id
      AND p.event_time >= c.first_cart
      AND p.event_time <  c.first_cart + INTERVAL '63 days'
    LEFT JOIN LATERAL (
        SELECT FLOOR(EXTRACT(EPOCH FROM (p.event_time - c.first_cart)) / 604800)::int + 1 AS wk
    ) w ON true
    GROUP BY c.user_id, c.cohort
),
s AS (
    SELECT d.days, u.*,
           CASE d.days WHEN 1 THEN u.buy_1d WHEN 3 THEN u.buy_3d ELSE u.buy_7d END AS bought_first
    FROM u
    CROSS JOIN (VALUES (1), (3), (7)) AS d(days)
)
SELECT
    days                                                            AS split_days,
    cohort,
    CASE WHEN bought_first THEN '산 손님' ELSE '버린 손님' END        AS grp,
    COUNT(*)                                                        AS users,
    ROUND(100.0 * COUNT(*) FILTER (WHERE w2) / COUNT(*), 2)         AS w2,
    ROUND(100.0 * COUNT(*) FILTER (WHERE w3) / COUNT(*), 2)         AS w3,
    ROUND(100.0 * COUNT(*) FILTER (WHERE w4) / COUNT(*), 2)         AS w4,
    ROUND(100.0 * COUNT(*) FILTER (WHERE w5) / COUNT(*), 2)         AS w5,
    CASE WHEN cohort <> '2020-01' THEN ROUND(100.0 * COUNT(*) FILTER (WHERE w6) / COUNT(*), 2) END AS w6,
    CASE WHEN cohort <> '2020-01' THEN ROUND(100.0 * COUNT(*) FILTER (WHERE w7) / COUNT(*), 2) END AS w7,
    CASE WHEN cohort <> '2020-01' THEN ROUND(100.0 * COUNT(*) FILTER (WHERE w8) / COUNT(*), 2) END AS w8,
    CASE WHEN cohort <> '2020-01' THEN ROUND(100.0 * COUNT(*) FILTER (WHERE w9) / COUNT(*), 2) END AS w9,
    ROUND(100.0 * COUNT(*) FILTER (WHERE w2 OR w3 OR w4 OR w5) / COUNT(*), 2) AS cum_4wk,
    CASE WHEN cohort <> '2020-01' THEN
         ROUND(100.0 * COUNT(*) FILTER (WHERE w2 OR w3 OR w4 OR w5 OR w6 OR w7 OR w8 OR w9) / COUNT(*), 2)
    END                                                             AS cum_8wk
FROM s
GROUP BY days, cohort, bought_first
ORDER BY days, cohort, bought_first DESC;

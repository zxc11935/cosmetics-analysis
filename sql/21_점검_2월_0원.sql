-- =====================================================================
-- 21. 점검 S13: 2월 가격 0 이하의 정체                  (6단계 전 점검)
-- 왜: 2월만 가격 0 이하가 다른 달의 7~12배(비율)였다. 장바구니에 자동으로 들어가는
--     0원 사은품이라면 알림 대상이 부풀려지므로, 어떤 행동에서 나왔는지와
--     알림에 얼마나 섞이는지 보려고.
--     처리 기준(결과 전): 0원 상품만 든 알림이 전체의 1% 이상이면 0원을 뺀 값도 함께 적고,
--     1% 미만이면 기록만 한다.
-- 결과 요약: 2월 급증은 담기(43,423행)·빼기(22,597행)의 0원이고 상품이 12,773개로 흩어져 있다.
--     0원 구매는 5개월 동안 1행뿐이다 → 사은품보다 담기·빼기 기록의 가격 누락으로 보인다(추정).
--     0원 상품만 든 48시간 알림은 0.16%(2월 0.75%) → 기준 미만, 기록만 한다.
--     음수 가격은 거의 구매에서만, 달마다 상품 5~6개 → 별개 현상(원인 미확인, 규모 작음).
-- 실행일: 2026-11-07
-- =====================================================================


-- ---------------------------------------------------------------------
-- 21-1. 가격 0 이하가 어떤 행동에서 나왔나
-- 왜: 사은품이면 상품 몇 개에 몰리고 구매에도 0원으로 찍힐 것이고,
--     기록 오류면 여러 상품에 흩어지고 특정 행동에만 몰릴 것이라서.
-- 결과 (0원 행 / 음수 행 / 서로 다른 상품):
--   달    조회               담기                 빼기                구매
--   10월  5,372 / 0 / 1,368  540 / 0 / 329        154 / 0 / 80        0 / 20 / 5
--   11월  8,394 / 0 / 1,660  2,528 / 0 / 916      703 / 0 / 322       0 / 17 / 5
--   12월  6,067 / 0 / 2,013  1,207 / 0 / 655      315 / 0 / 201       0 / 18 / 5
--   1월   5,423 / 2 / 1,335  1,672 / 0 / 541      527 / 1 / 244       1 / 36 / 6
--   2월   5,234 / 0 / 1,803  43,423 / 0 / 12,773  22,597 / 2 / 9,263  0 / 35 / 5
--   → 2월은 조회의 0원이 다른 달과 같은데 담기·빼기만 크게 튄다. 상품 12,773개로 흩어짐.
-- ---------------------------------------------------------------------
SELECT source_file, event_type,
       COUNT(*) FILTER (WHERE price = 0)            AS zero_rows,
       COUNT(*) FILTER (WHERE price < 0)            AS negative_rows,
       COUNT(DISTINCT product_id)                   AS products
FROM cosmetics.events_raw
WHERE price <= 0
GROUP BY source_file, event_type
ORDER BY MIN(event_time), event_type;


-- ---------------------------------------------------------------------
-- 21-2. 48시간 알림 중 0원 상품이 든 알림
-- 왜: 남은 상품이 전부 0원인 알림은 보낼 의미가 없을 수 있어서, 얼마나 되는지 보려고.
-- 결과:
--   발송 달   알림      0원 상품 포함   0원 상품만   비율
--   2019-10   123,824   127             19           0.02%
--   2019-11   86,735    491             69           0.08%
--   2019-12   78,620    295             63           0.08%
--   2020-01   81,556    294             60           0.07%
--   2020-02   65,037    1,122           491          0.75%
--   전체      435,772   2,329           702          0.16%  (16-6과 같은 알림 수)
--   → 기준(1%) 미만. 결론 숫자는 그대로 둔다.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH a AS (
    SELECT e.user_id, e.ep, e.send_time,
        COUNT(*) FILTER (
            WHERE LEAST(p.first_same, p.first_similar, p.first_remove) IS NULL
               OR LEAST(p.first_same, p.first_similar, p.first_remove) >= e.send_time) AS pend,
        COUNT(*) FILTER (
            WHERE (LEAST(p.first_same, p.first_similar, p.first_remove) IS NULL
                OR LEAST(p.first_same, p.first_similar, p.first_remove) >= e.send_time)
              AND f.cart_price <= 0) AS pend_zero
    FROM cosmetics.alert_episodes e
    JOIN cosmetics.pair_times p
      ON  p.user_id   = e.user_id
      AND p.cart_time >= e.ep_start
      AND p.cart_time <= e.ep_end
    JOIN cosmetics.cart_first f
      ON  f.user_id    = p.user_id
      AND f.product_id = p.product_id
    WHERE e.hours = 48
      AND e.send_time < '2020-02-23 00:00:00+00'
    GROUP BY e.user_id, e.ep, e.send_time
)
SELECT
    COALESCE(to_char(send_time AT TIME ZONE 'UTC', 'YYYY-MM'), '전체') AS send_month,
    COUNT(*)                                                       AS alerts,
    COUNT(*) FILTER (WHERE pend_zero > 0)                          AS with_zero,
    COUNT(*) FILTER (WHERE pend_zero = pend)                       AS only_zero,
    ROUND(100.0 * COUNT(*) FILTER (WHERE pend_zero = pend) / COUNT(*), 2) AS only_zero_pct
FROM a
WHERE pend > 0
GROUP BY ROLLUP (to_char(send_time AT TIME ZONE 'UTC', 'YYYY-MM'))
ORDER BY send_month;

-- =====================================================================
-- 31. 검증 V8: 점검에서 "나중에 계산하자"고 남긴 4개                    (6단계 검증)
-- 왜: 6단계 전 점검(docs/05)에서 결론을 해석하는 데 필요하지만 계산하지 않은 값이 4개 있었다.
--   (a) 늦게 보내는 진짜 대가(점검 I4)   (b) 최소 간격 때문에 늦게 간 상품 다시 세기(점검 S5)
--   (c) 담기 기록 없이 일어난 빼기(점검 S1)   (d) 기회의 크기를 가격 합계로(점검 I1)
-- 판정 기준이 아니라 값을 기록하는 항목이다. (b)로 짧은 규칙의 결론이 바뀌면 10절을 다시 본다.
-- 실행일: 2026-11-09
-- =====================================================================


-- ---------------------------------------------------------------------
-- 31-1. (a) 늦게 보내는 진짜 대가
-- 왜: D1에서 "알림 없이는 안 살 쌍"(대기 쌍 - 낭비)이 1시간 2,270,716 → 48시간 1,949,125로
--     321,591쌍 줄었다. 이 차이는 두 가지가 섞여 있다.
--       ① 1시간 뒤 ~ T 사이에 빼고 떠난 쌍: T에 보내면 이 쌍에는 알림이 못 간다(진짜 대가)
--       ② T에도 남아 있지만, 재는 7일이 뒤로 밀려 '알아서 산 쌍'으로 칸만 옮긴 쌍
--         (1시간 + 7일 뒤 ~ T + 7일 사이에 산 쌍)
--     1시간에 '안 살 쌍'이었으면 1시간 ~ 1시간+7일 사이에 안 샀으므로, T 전에 사서 빠질 수는 없다.
--     그래서 차이 = ① + ② 로 딱 나뉜다(확인용 열 check).
--     같은 대상(D1의 cart_times)에서 T = 4, 24, 48시간을 본다.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH t(hours) AS (VALUES (4), (24), (48)),
base AS (
    -- 1시간에 '알림 없이는 안 살 쌍': 1시간에 남아 있고, 1시간 뒤 7일 안에 안 산 쌍
    SELECT c.*,
           LEAST(c.first_same, c.first_similar)                 AS first_buy,
           LEAST(c.first_same, c.first_similar, c.first_remove) AS first_resolved
    FROM cosmetics.cart_times c
    WHERE (LEAST(c.first_same, c.first_similar, c.first_remove) IS NULL
           OR LEAST(c.first_same, c.first_similar, c.first_remove) >= c.cart_time + INTERVAL '1 hour')
      AND NOT COALESCE(LEAST(c.first_same, c.first_similar)
                       < c.cart_time + INTERVAL '1 hour' + INTERVAL '7 days', false)
)
SELECT t.hours,
       COUNT(*)                                                                         AS nobuy_1h,
       COUNT(*) FILTER (WHERE b.first_resolved < b.cart_time + make_interval(hours => t.hours)) AS left_before_t,     -- ①
       COUNT(*) FILTER (WHERE (b.first_resolved IS NULL
                               OR b.first_resolved >= b.cart_time + make_interval(hours => t.hours))
                          AND b.first_buy < b.cart_time + make_interval(hours => t.hours) + INTERVAL '7 days') AS shifted, -- ②
       COUNT(*) FILTER (WHERE (b.first_resolved IS NULL
                               OR b.first_resolved >= b.cart_time + make_interval(hours => t.hours))
                          AND NOT COALESCE(b.first_buy < b.cart_time + make_interval(hours => t.hours) + INTERVAL '7 days', false)) AS nobuy_t,
       COUNT(*) FILTER (WHERE b.first_resolved < b.cart_time + make_interval(hours => t.hours)
                          AND b.first_resolved = b.first_remove)                       AS left_by_remove   -- ①이 모두 빼기인지 확인
FROM base b
CROSS JOIN t
GROUP BY t.hours
ORDER BY t.hours;
-- 확인: nobuy_1h = 2,270,716, nobuy_t(48) = 1,949,125, left_before_t + shifted = nobuy_1h - nobuy_t,
--       left_by_remove = left_before_t 이어야 한다.
-- 결과:  T   1시간 안 살 쌍   ① 빼고 떠남        ② 칸만 옮김   T에 안 살 쌍
--         4   2,270,716        88,596 (3.9%)      3,479         2,178,641
--         24  2,270,716        217,482 (9.6%)     15,584        2,037,650
--         48  2,270,716        293,914 (12.9%)    27,677        1,949,125
--   → 확인 통과(① + ② = 차이, ①은 모두 빼기). 48시간의 대가 321,591쌍 중 91.4%가 ①.


-- ---------------------------------------------------------------------
-- 31-2. (b) 최소 간격 때문에 늦게 간 상품을, 원래 보낼 때 남아 있던 상품으로 다시 세기
-- 왜: 17-3은 구간에서 새로 담은 상품 전부로 셌다. 원래 보낼 때(최소 간격이 없을 때) 이미 사거나
--     뺀 상품은 알림 대상이 아니므로 빼야 한다. 그리고 늦어지는 동안 사거나 빼서
--     결국 알림을 못 받은 상품(놓친 상품)도 따로 센다.
--       분모        = 원래 보낼 때 남아 있던 상품
--       늦게 간 상품 = 그중 실제 발송이 원래보다 늦은 상품
--       늦게 받은 상품 = 늦게 간 상품 중 실제 발송 때도 남아 있던 상품 → 평균 지연을 여기서 잰다
--       놓친 상품   = 늦게 간 상품 중 실제 발송 전에 사거나 뺀 상품
--     실제 발송이 2020-02-23 전인 묶음만 본다(17-3과 같음). 묶음 안 상품이 모두 끝나 알림이
--     안 나간 묶음도 넣는다(그 상품은 '놓친 상품').
--     확인: T=12, M=12는 최소 간격이 안 걸리므로 늦게 간 상품이 0이어야 한다.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH fin AS (
    -- 묶음마다 마지막 줄 = 실제 발송 시각(cand)
    SELECT DISTINCT ON (hours, mh, user_id, grp_id)
           hours, mh, user_id, grp_id, cand
    FROM cosmetics.alert_sim
    ORDER BY hours, mh, user_id, grp_id, k DESC
),
x AS (
    SELECT a.hours, a.mh, a.user_id, a.k, a.ep_due, f.cand
    FROM cosmetics.alert_sim a
    JOIN fin f USING (hours, mh, user_id, grp_id)
    WHERE f.cand < '2020-02-23 00:00:00+00'
      AND a.ep_items > 0
),
it AS (
    SELECT x.hours, x.mh, x.ep_due, x.cand,
           LEAST(p.first_same, p.first_similar, p.first_remove) AS res
    FROM x
    JOIN cosmetics.alert_episodes e
      ON e.hours = x.hours AND e.user_id = x.user_id AND e.ep = x.k
    JOIN cosmetics.pair_times p
      ON  p.user_id   = e.user_id
      AND p.cart_time >= e.ep_start
      AND p.cart_time <= e.ep_end
)
SELECT hours, mh,
       COUNT(*) FILTER (WHERE res IS NULL OR res >= ep_due)                                  AS items_due,
       ROUND(100.0 * COUNT(*) FILTER (WHERE (res IS NULL OR res >= ep_due) AND cand > ep_due)
                   / COUNT(*) FILTER (WHERE res IS NULL OR res >= ep_due), 2)                AS delayed_pct,
       ROUND(100.0 * COUNT(*) FILTER (WHERE (res IS NULL OR res >= cand) AND cand > ep_due)
                   / COUNT(*) FILTER (WHERE res IS NULL OR res >= ep_due), 2)                AS late_got_pct,
       ROUND(100.0 * COUNT(*) FILTER (WHERE res >= ep_due AND res < cand AND cand > ep_due)
                   / COUNT(*) FILTER (WHERE res IS NULL OR res >= ep_due), 2)                AS missed_pct,
       ROUND(AVG(EXTRACT(EPOCH FROM (cand - ep_due)) / 3600)
                 FILTER (WHERE (res IS NULL OR res >= cand) AND cand > ep_due), 1)           AS avg_delay_h
FROM it
GROUP BY hours, mh
ORDER BY hours, mh;
-- 비교: 17-3의 늦게 간 상품(구간의 모든 새 상품 기준) 1시간 11.04 / 15.67 / 20.66%,
--       4시간 4.53 / 10.02 / 15.84%, 12시간 0.00 / 4.65 / 11.02%
-- 결과(%):  T   M    남은 상품   늦게 감   늦게 받음   놓침   평균 지연(시간)
--           1   12   2,729,414   11.27     9.99        1.28   6.5
--           1   24   2,728,614   16.49     13.43       3.06   13.0
--           1   48   2,726,179   22.19     16.50       5.69   27.3
--           4   12   2,565,572   4.51      4.36        0.15   3.9
--           4   24   2,565,231   10.11     8.99        1.12   9.2
--           4   48   2,563,376   16.27     13.16       3.12   22.9
--           12  12   2,426,568   0.00      0.00        0.00   -
--           12  24   2,426,368   4.62      4.49        0.13   4.9
--           12  48   2,425,160   10.91     9.56        1.35   18.5
--   → 확인 통과(12·12는 0). 17-3과 차이 최대 1.52%p(1·48, 반올림 전 22.1864 − 20.6640, python/V8_최소간격_대조.py)로 거의 같아 짧은 규칙의 결론은 그대로.


-- ---------------------------------------------------------------------
-- 31-3. (c) 담기 기록 없이 일어난 빼기
-- 왜: 이벤트 순서 점검. 빼기는 담은 상품에서만 일어나야 한다. 담기 기록이 없는데 빼기가 있으면
--     ① 데이터 시작(10-01) 전에 담은 상품이거나 ② 기록이 빠진 것이다.
--     ①이면 10월 초에 몰려 있어야 한다. 같은 시각의 중복 빼기는 1번으로 센다(V5).
--     '담기 기록 없음' = 그 손님이 그 상품을 데이터 안에서 빼기 시각 이전(같은 시각 포함)에 담은 적이 없음.
-- 결과: 기간         빼기      한 번도 안 담음  첫 담기 전에 뺌  비율
--       10월 첫 주   130,899   43,497           5,938            37.77%
--       10월 나머지  446,680   85,422           7,640            20.83%
--       11월         701,250   82,969           6,701            12.79%
--       12월         496,498   46,097           3,495            9.99%
--       1월          609,883   52,514           5,248            9.47%
--       2월          600,463   47,682           2,624            8.38%
--   → 시작 직후 높고 갈수록 준다(시작 전 담기). 12~2월에도 8~10%라 한계 16에 기록.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH r AS (
    SELECT DISTINCT user_id, product_id, event_time FROM cosmetics.removes
)
SELECT CASE WHEN r.event_time < '2019-10-08 00:00:00+00' THEN '2019-10 첫 주'
            ELSE to_char(r.event_time AT TIME ZONE 'UTC', 'YYYY-MM') END        AS period,
       COUNT(*)                                                                 AS removes,
       COUNT(*) FILTER (WHERE f.cart_time IS NULL)                              AS never_carted,
       COUNT(*) FILTER (WHERE f.cart_time > r.event_time)                       AS before_first_cart,
       ROUND(100.0 * COUNT(*) FILTER (WHERE f.cart_time IS NULL OR f.cart_time > r.event_time)
                   / COUNT(*), 2)                                               AS no_cart_pct
FROM r
LEFT JOIN cosmetics.cart_first f USING (user_id, product_id)
GROUP BY 1
ORDER BY 1;


-- ---------------------------------------------------------------------
-- 31-4. (d) 기회의 크기를 가격 합계로
-- 왜: 결론이 "알림을 몇 통 덜 보내나"(비용)만 말해서, "알림 대상 장바구니가 얼마나 큰가"를
--     가격으로도 보려고. 가격 단위를 몰라서 절대 금액이 아니라 구매 가격 합계 대비 비중으로 쓴다.
--     주문번호·수량이 없어 '매출'이 아니라 '가격 합계'다(한계 4).
--     48시간 알림(D3와 같은 정의, 발송 2020-02-23 전)에 담긴 '남은 상품'의 담을 때 가격 합계와,
--     같은 기간(2019-10-01 ~ 2020-02-22) 구매 이벤트 가격 합계를 비교한다.
--     가격 0 이하는 뺀다(4-1). 구매 가격 합계는 완전 중복을 1건으로 센다(V5).
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH items AS (
    SELECT f.cart_price AS price,
           LEAST(p.first_same, p.first_similar) < e.send_time + INTERVAL '7 days' AS bought_7d
    FROM cosmetics.alert_episodes e
    JOIN cosmetics.pair_times p
      ON  p.user_id   = e.user_id
      AND p.cart_time >= e.ep_start
      AND p.cart_time <= e.ep_end
    JOIN cosmetics.cart_first f
      ON  f.user_id = p.user_id AND f.product_id = p.product_id
    WHERE e.hours = 48
      AND e.send_time < '2020-02-23 00:00:00+00'
      AND (LEAST(p.first_same, p.first_similar, p.first_remove) IS NULL
           OR LEAST(p.first_same, p.first_similar, p.first_remove) >= e.send_time)
),
buys AS (
    SELECT DISTINCT event_time, product_id, user_id, user_session, price
    FROM cosmetics.events_raw
    WHERE event_type = 'purchase'
      AND event_time < '2020-02-23 00:00:00+00'
      AND price > 0
)
SELECT
    (SELECT COUNT(*) FROM items)                                                   AS pend_items,
    (SELECT COUNT(*) FROM items WHERE price > 0)                                   AS pend_items_priced,
    (SELECT ROUND(SUM(price)) FROM items WHERE price > 0)                          AS pend_value,
    (SELECT ROUND(SUM(price)) FROM items WHERE price > 0 AND bought_7d)            AS pend_value_bought,
    (SELECT ROUND(SUM(price)) FROM buys)                                           AS buy_value,
    (SELECT COUNT(*) FROM buys)                                                    AS buy_rows,
    ROUND(100.0 * (SELECT SUM(price) FROM items WHERE price > 0)
                / (SELECT SUM(price) FROM buys), 1)                                AS pend_vs_buy_pct,
    ROUND(100.0 * (SELECT SUM(price) FROM items WHERE price > 0 AND bought_7d)
                / (SELECT SUM(price) FROM items WHERE price > 0), 2)               AS bought_value_pct;
-- pend_vs_buy_pct: 48시간 알림에 담긴 남은 상품의 가격 합계가 같은 기간 구매 가격 합계의 몇 %인가
-- bought_value_pct: 그중 알림 없이도 7일 안에 산 상품의 가격 비중(가격으로 본 낭비율)
-- 결과: 남은 상품 2,064,078개(가격 있음 2,045,478) / 가격 합계 11,103,155 / 그중 알아서 산 598,767
--       같은 기간 구매 1,227,792건, 가격 합계 6,058,530
--   → 남은 상품 가격 합계 = 구매 가격 합계의 183.3%, 가격으로 본 낭비 비중 5.39%.

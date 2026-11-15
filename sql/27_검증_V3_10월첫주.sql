-- =====================================================================
-- 27. 검증 V3-4: 10월 첫 주(10-01 ~ 10-07)에 담은 쌍을 빼면              (6단계 검증)
-- 왜: 데이터가 2019-10-01에 시작해서, 첫 주에 담은 쌍은 그 전의 기록(전에 담았다 뺐는지,
--     같은 카테고리를 이미 샀는지)이 안 보인다. 이런 쌍이 섞여 결론을 비뚤게 만들었는지 보려고.
--     H7·H8·H11·H12와 결론 ④는 이미 10-08 또는 11-01부터라 이 검증과 상관없다.
-- 통과 기준은 결과 전에 정의서 9-2(V3-4)에 적었다.
-- 실행일: 2026-11-09
-- =====================================================================


-- ---------------------------------------------------------------------
-- 27-1. 쌍 단위 추천 시점(결론 ①), 전체 vs 10-08 이후
-- 왜: D1과 같은 쌍·같은 정의(cart_times, 7일)에서 첫 주만 빼고 낭비율을 다시 본다.
--     week1_share는 첫 주 쌍이 대기 쌍에서 차지하는 비중(얼마나 섞였나).
-- 결과(낭비율 %):
--   T    전체   10-08이후  첫주비중
--   1    18.86  19.14      6.5
--   24   9.85   10.04      6.8
--   48   7.48   7.64       6.9
--   72   6.12   6.26       7.0
--   → 전체 값이 D1과 같음(확인 통과). 10-08 이후도 절반 기준(9.57%)을 처음 지키는 건 48시간 → 같음.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH t(hours) AS (
    VALUES (1), (3), (4), (6), (10), (12), (24), (48), (72)
),
x AS (
    SELECT t.hours,
           c.cart_time >= '2019-10-08 00:00:00+00'                     AS after_wk1,
           c.cart_time + make_interval(hours => t.hours)               AS send_time,
           LEAST(c.first_same, c.first_similar)                        AS first_buy,
           LEAST(c.first_same, c.first_similar, c.first_remove)        AS first_resolved
    FROM cosmetics.cart_times c
    CROSS JOIN t
),
y AS (
    -- 대기 쌍(발송 시점까지 안 끝난 쌍)만 남기고, 7일 안에 알아서 샀는지 표시
    SELECT hours, after_wk1,
           (first_buy < send_time + INTERVAL '7 days') AS wasted
    FROM x
    WHERE first_resolved IS NULL OR first_resolved >= send_time
)
SELECT
    hours,
    ROUND(100.0 * COUNT(*) FILTER (WHERE wasted) / COUNT(*), 2)                          AS all_pairs,
    ROUND(100.0 * COUNT(*) FILTER (WHERE wasted AND after_wk1)
                / COUNT(*) FILTER (WHERE after_wk1), 2)                                  AS from_1008,
    ROUND(100.0 * COUNT(*) FILTER (WHERE NOT after_wk1) / COUNT(*), 1)                   AS week1_share
FROM y
GROUP BY hours
ORDER BY hours;


-- ---------------------------------------------------------------------
-- 27-2. 알림 단위 추천 시점(결론 ①③), 전체 vs 10-08 이후에 시작한 알림
-- 왜: 알림 단위는 구간(묶음)이 시작한 시각으로 나눈다. 엄격·느슨·중간값을 모두 본다.
-- 결과(%): T  엄격 전체→이후  느슨 전체→이후  중간 전체→이후  첫주비중
--   1    15.95→17.22  11.35→12.25  14.22→15.36  11.8
--   12   10.65→11.67  6.86→7.52    9.23→10.11   13.1
--   24   7.77→8.59    4.76→5.26    6.62→7.32    14.0
--   48   5.57→6.23    3.21→3.59    4.66→5.21    14.9
--   → 10-08 이후도 셋 다 24시간. 엄격은 8.59% vs 기준선 8.61%로 겨우 통과.
-- ---------------------------------------------------------------------
WITH a AS (
    SELECT hours,
           ep_start >= '2019-10-08 00:00:00+00'             AS after_wk1,
           pending_bought > 0                               AS strict_hit,
           pending_bought = pending_items                   AS lenient_hit,
           pending_bought::numeric / pending_items          AS share
    FROM cosmetics.alerts
    WHERE pending_items > 0
)
SELECT
    hours,
    ROUND(100.0 * COUNT(*) FILTER (WHERE strict_hit) / COUNT(*), 2)                      AS strict_all,
    ROUND(100.0 * COUNT(*) FILTER (WHERE strict_hit AND after_wk1)
                / COUNT(*) FILTER (WHERE after_wk1), 2)                                  AS strict_1008,
    ROUND(100.0 * COUNT(*) FILTER (WHERE lenient_hit) / COUNT(*), 2)                     AS lenient_all,
    ROUND(100.0 * COUNT(*) FILTER (WHERE lenient_hit AND after_wk1)
                / COUNT(*) FILTER (WHERE after_wk1), 2)                                  AS lenient_1008,
    ROUND(100 * AVG(share), 2)                                                           AS mid_all,
    ROUND(100 * AVG(share) FILTER (WHERE after_wk1), 2)                                  AS mid_1008,
    ROUND(100.0 * COUNT(*) FILTER (WHERE NOT after_wk1) / COUNT(*), 1)                   AS week1_share
FROM a
GROUP BY hours
ORDER BY hours;


-- ---------------------------------------------------------------------
-- 27-3. 알림 감소(결론 ②), 48시간 알림, 전체 vs 10-08 이후
-- 왜: 첫 주는 앞선 빼기·구매가 안 보여 '이미 끝난 상품'이 적게 잡히고, 그래서 감소가 작게
--     나왔을 수 있다(V2-3에서 10월 감소 13.3%). 첫 주를 빼면 감소가 어떻게 되는지 본다.
--     단순 알림 = 같은 상품을 아직 안 산 상품이 하나라도 있으면 보냄
--     우리 알림 = 안 샀고, 같은 카테고리도 안 샀고, 빼지도 않은 상품이 하나라도 있으면 보냄
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH ep AS (
    SELECT e.user_id, e.ep,
           e.ep_start >= '2019-10-08 00:00:00+00' AS after_wk1,
        COUNT(*) FILTER (WHERE p.first_same IS NULL OR p.first_same >= e.send_time) AS simple_items,
        COUNT(*) FILTER (
            WHERE LEAST(p.first_same, p.first_similar, p.first_remove) IS NULL
               OR LEAST(p.first_same, p.first_similar, p.first_remove) >= e.send_time) AS pend
    FROM cosmetics.alert_episodes e
    JOIN cosmetics.pair_times p
      ON  p.user_id   = e.user_id
      AND p.cart_time >= e.ep_start
      AND p.cart_time <= e.ep_end
    WHERE e.hours = 48
      AND e.send_time < '2020-02-23 00:00:00+00'
    GROUP BY e.user_id, e.ep, e.ep_start
)
SELECT
    COUNT(*) FILTER (WHERE simple_items > 0)                    AS simple_all,
    COUNT(*) FILTER (WHERE pend > 0)                            AS rule_all,
    COUNT(*) FILTER (WHERE simple_items > 0 AND after_wk1)      AS simple_1008,
    COUNT(*) FILTER (WHERE pend > 0 AND after_wk1)              AS rule_1008
FROM ep;
-- 감소 = 1 - 우리 알림 / 단순 알림. 전체 값은 533,792 → 435,772(18.4%)와 같아야 한다.
-- 결과: 전체 533,792 → 435,772 (18.4%), 10-08 이후 464,034 → 370,796 (20.1%)
--   → 뺀 첫 주만 보면 69,758 → 64,976 (6.9%). 첫 주는 앞선 기록이 안 보여 감소가 작게 잡힌다(추정).

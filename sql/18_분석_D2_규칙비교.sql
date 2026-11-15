-- =====================================================================
-- 18. 분석 순서 8: D2 다듬은 규칙 vs 단순한 규칙          (절차 5단계)
-- 왜: 최종 결론 문장(정의서 2-4)의 "단순 기준보다 발송량이 X% 적다"를 알림(사람) 단위로 채우려고.
--     단순한 규칙 = 그 상품을 아직 안 산 상품이 하나라도 있으면 보냄(뺀 상품, 같은 류를 산 경우 포함).
--     우리 규칙 = 사지도, 같은 카테고리 다른 상품을 사지도, 빼지도 않은 상품이 있어야 보냄.
--     A/B에 넣는 24·48시간 규칙만 계산했다.
-- 결과:
--   T    단순한 규칙 알림   우리 규칙 알림   알림 감소   단순 상품    우리 상품    상품 감소
--   24   574,998            476,225          17.2%       3,412,641    2,236,882    34.5%
--   48   533,792            435,772          18.4%       3,329,736    2,064,078    38.0%
--   → 우리 규칙 알림 수가 16-6과 같음(확인 통과).
--     한 통에 상품이 여러 개 묶여 있어, 일부를 빼도 하나라도 남으면 알림은 나간다.
--     그래서 알림 감소(18.4%)가 상품 감소(38.0%)보다 작다.
--     상품 감소 38.0%는 쌍 단위 D1(37.0%)과 거의 같다.
-- =====================================================================
SET work_mem = '256MB';

WITH ep AS (
    SELECT e.hours, e.user_id, e.ep,
           COUNT(*) FILTER (WHERE p.first_same IS NULL
                               OR p.first_same >= e.send_time) AS simple_items
    FROM cosmetics.alert_episodes e
    JOIN cosmetics.pair_times p
      ON  p.user_id   = e.user_id
      AND p.cart_time >= e.ep_start
      AND p.cart_time <= e.ep_end
    WHERE e.send_time < '2020-02-23 00:00:00+00'
      AND e.hours IN (24, 48)
    GROUP BY e.hours, e.user_id, e.ep
),
s AS (
    SELECT hours,
           COUNT(*) FILTER (WHERE simple_items > 0) AS simple_alerts,
           SUM(simple_items)                        AS simple_items
    FROM ep
    GROUP BY hours
),
r AS (
    SELECT hours,
           COUNT(*) FILTER (WHERE pending_items > 0) AS rule_alerts,
           SUM(pending_items)                        AS rule_items
    FROM cosmetics.alerts
    WHERE hours IN (24, 48)
    GROUP BY hours
)
SELECT
    s.hours,
    s.simple_alerts,
    r.rule_alerts,
    ROUND(100.0 * (1 - r.rule_alerts::numeric / s.simple_alerts), 1) AS fewer_alerts_pct,
    s.simple_items,
    r.rule_items,
    ROUND(100.0 * (1 - r.rule_items::numeric / s.simple_items), 1)   AS fewer_items_pct
FROM s
JOIN r USING (hours)
ORDER BY s.hours;

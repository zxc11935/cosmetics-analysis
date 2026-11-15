-- =====================================================================
-- 23. A/B 다시 설계(E1): 대조군의 예상 구매율            (8단계 준비, 점검 뒤)
-- 왜: 네 그룹을 같은 사람·같은 시각·같은 기간으로 재도록 바꿨으니(docs/05 'A/B 다시 설계' 2번),
--     표본 수 계산에 넣을 대조군 예상값(알림 없이 14일 안에 산 비율)을 다시 구하려고.
--     데이터 속 구매는 모두 알림 없이 일어난 것이라 이 값이 대조군 예상값이 된다.
--     실험 기간은 2019-11-01 ~ 2020-02-14로 가정(넣은 뒤 14일을 끝까지 보려고 2-15 전까지).
-- 결과:
--   층                  사람       14일 안 산 비율
--   첫 장바구니 손님    179,118    8.76%
--   그 밖의 손님        30,404     22.44%
--   전체                209,522    10.75%
--   → 두 층이 2.56배 달라 층으로 나눠 배정하는 게 맞다.
--   표본 수(그룹당, 상대 10% 효과, 유의수준 5% ÷ 3, 검정력 80%):
--     전체 18,138명(네 그룹 72,550명, 이 몰 유입 기준 약 1.2개월)
--     층별로도 같은 정밀도를 원하면: 첫 장바구니 22,784명(약 1.8개월), 그 밖의 손님 7,484명(약 3.4개월)
-- 실행일: 2026-11-07
-- =====================================================================
SET work_mem = '256MB';

WITH e AS (
    SELECT e.user_id, e.ep, e.ep_start, e.send_time AS entry_time,
        COUNT(*) FILTER (
            WHERE LEAST(p.first_same, p.first_similar, p.first_remove) IS NULL
               OR LEAST(p.first_same, p.first_similar, p.first_remove) >= e.send_time) AS pend,
        COUNT(*) FILTER (
            WHERE (LEAST(p.first_same, p.first_similar, p.first_remove) IS NULL
                OR LEAST(p.first_same, p.first_similar, p.first_remove) >= e.send_time)
              AND LEAST(p.first_same, p.first_similar) < e.send_time + INTERVAL '14 days') AS bought_14d
    FROM cosmetics.alert_episodes e
    JOIN cosmetics.pair_times p
      ON  p.user_id   = e.user_id
      AND p.cart_time >= e.ep_start
      AND p.cart_time <= e.ep_end
    WHERE e.hours = 4
      AND e.send_time >= '2019-11-01 00:00:00+00'
      AND e.send_time <  '2020-02-15 00:00:00+00'
    GROUP BY e.user_id, e.ep, e.ep_start, e.send_time
),
first_entry AS (
    SELECT DISTINCT ON (user_id) *
    FROM e
    WHERE pend > 0
    ORDER BY user_id, entry_time
),
fc AS (
    SELECT user_id, MIN(event_time) AS first_cart
    FROM cosmetics.carts
    GROUP BY user_id
)
SELECT
    COALESCE(CASE WHEN f.ep_start = fc.first_cart THEN '1_첫 장바구니 손님'
                  ELSE '2_그 밖의 손님' END, '전체')               AS stratum,
    COUNT(*)                                                       AS people,
    ROUND(100.0 * COUNT(*) FILTER (WHERE f.bought_14d > 0) / COUNT(*), 2) AS bought_14d_pct
FROM first_entry f
JOIN fc USING (user_id)
GROUP BY ROLLUP (CASE WHEN f.ep_start = fc.first_cart THEN '1_첫 장바구니 손님'
                      ELSE '2_그 밖의 손님' END)
ORDER BY stratum;

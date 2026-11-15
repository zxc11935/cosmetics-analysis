-- =====================================================================
-- 24. 검증 V2: 기간을 바꿔도 결론이 버티나                (6단계 검증)
-- 왜: 48시간과 등급은 5개월 전체를 보고 정하고 같은 데이터로 확인했다.
--     앞 기간(10~12월)으로 정했어도 같은 결론이 나오는지, 뒤 기간(1~2월)에도 맞는지,
--     달마다 같은 방향인지 보려고. 통과 기준은 결과 전에 정의서 9-2에 적었다.
-- 실행일: 2026-11-09
-- =====================================================================


-- ---------------------------------------------------------------------
-- 24-1. 쌍 단위 추천 시점(결론 ①)의 기간 확인
-- 왜: D1과 같은 쌍·같은 정의로, 담은 달만 나눠 낭비율을 다시 계산하려고.
-- 결과(낭비율 %):
--   T    전체    앞(10~12)  뒤(1~2)  10월   11월   12월   1월    2월
--   1    18.86   19.29      18.08    17.60  21.75  18.04  18.92  16.88
--   3    15.25   15.58      14.66    14.28  17.61  14.47  15.39  13.62
--   4    14.63   14.96      14.04    13.72  16.90  13.92  14.71  13.10
--   6    13.86   14.15      13.36    13.02  15.97  13.10  13.99  12.46
--   10   12.93   13.15      12.53    12.15  14.85  12.13  13.13  11.68
--   12   12.44   12.65      12.08    11.69  14.23  11.73  12.70  11.20
--   24   9.85    10.00      9.56     9.17   11.45  9.13   10.09  8.81
--   48   7.48    7.49       7.48     6.97   8.53   6.76   7.96   6.80
--   72   6.12    6.11       6.15     5.80   6.88   5.48   6.60   5.53
--   → 전체 값이 D1과 같음(확인 통과). 앞·뒤 기간과 다섯 달 모두 48시간을 고름 → 통과.
--     24시간은 모든 범위에서 절반 기준을 아슬아슬하게 넘음(12월 0.11%p 차이).
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH t(hours) AS (
    VALUES (1), (3), (4), (6), (10), (12), (24), (48), (72)
),
x AS (
    SELECT to_char(c.cart_time AT TIME ZONE 'UTC', 'MM')               AS m,
           t.hours,
           c.cart_time + make_interval(hours => t.hours)               AS send_time,
           LEAST(c.first_same, c.first_similar)                        AS first_buy,
           LEAST(c.first_same, c.first_similar, c.first_remove)        AS first_resolved
    FROM cosmetics.cart_times c
    CROSS JOIN t
),
y AS (
    SELECT m, hours,
           (first_resolved IS NULL OR first_resolved >= send_time)     AS pending,
           (first_resolved IS NULL OR first_resolved >= send_time)
             AND first_buy < send_time + INTERVAL '7 days'             AS wasted
    FROM x
)
SELECT
    hours,
    ROUND(100.0 * COUNT(*) FILTER (WHERE wasted)
                / NULLIF(COUNT(*) FILTER (WHERE pending), 0), 2)                         AS all_5m,
    ROUND(100.0 * COUNT(*) FILTER (WHERE wasted  AND m IN ('10','11','12'))
                / NULLIF(COUNT(*) FILTER (WHERE pending AND m IN ('10','11','12')), 0), 2) AS early_10_12,
    ROUND(100.0 * COUNT(*) FILTER (WHERE wasted  AND m IN ('01','02'))
                / NULLIF(COUNT(*) FILTER (WHERE pending AND m IN ('01','02')), 0), 2)      AS late_01_02,
    ROUND(100.0 * COUNT(*) FILTER (WHERE wasted  AND m = '10') / NULLIF(COUNT(*) FILTER (WHERE pending AND m = '10'), 0), 2) AS oct,
    ROUND(100.0 * COUNT(*) FILTER (WHERE wasted  AND m = '11') / NULLIF(COUNT(*) FILTER (WHERE pending AND m = '11'), 0), 2) AS nov,
    ROUND(100.0 * COUNT(*) FILTER (WHERE wasted  AND m = '12') / NULLIF(COUNT(*) FILTER (WHERE pending AND m = '12'), 0), 2) AS dec,
    ROUND(100.0 * COUNT(*) FILTER (WHERE wasted  AND m = '01') / NULLIF(COUNT(*) FILTER (WHERE pending AND m = '01'), 0), 2) AS jan,
    ROUND(100.0 * COUNT(*) FILTER (WHERE wasted  AND m = '02') / NULLIF(COUNT(*) FILTER (WHERE pending AND m = '02'), 0), 2) AS feb
FROM y
GROUP BY hours
ORDER BY hours;


-- ---------------------------------------------------------------------
-- 24-2. 알림 단위 추천 시점의 기간 확인
-- 왜: 같은 규칙을 알림 단위에 대면 24시간이었다(점검 I7). 이것도 기간을 바꿔 버티는지 보려고.
--     기간은 알림 구간이 시작된 달로 나눈다. 엄격·느슨 모두 본다.
-- 결과(알아서 산 알림 %):
--   T    엄격 전체  앞     뒤     느슨 전체  앞     뒤     엄격 10월  11월   12월   1월    2월
--   1    15.95      15.52  16.75  11.35      10.95  12.08  12.07      19.52  15.98  17.27  16.05
--   4    12.93      12.51  13.71  8.67       8.32   9.34   9.60       16.03  12.90  14.10  13.18
--   12   10.65      10.22  11.49  6.86       6.50   7.55   7.77       13.27  10.53  11.93  10.88
--   24   7.77       7.40   8.49   4.76       4.47   5.31   5.55       9.81   7.64   8.85   7.99
--   48   5.57       5.28   6.17   3.21       3.00   3.65   3.98       6.99   5.52   6.51   5.66
--   → 전체 값이 D3와 같음(확인 통과).
--     엄격: 앞 기간 24시간, 뒤 기간 48시간(24시간 8.49% > 절반 8.38%) → 흔들림.
--           달별 10·12·2월 24시간, 11·1월 48시간. 24시간과 기준선 차이: 10월 -0.49, 11월 +0.05,
--           12월 -0.34, 1월 +0.21, 2월 -0.03%p(반올림 전 값, python/V4_검증값_대조.py).
--     느슨: 앞·뒤 기간 모두 24시간 → 통과.
--     48시간은 모든 기간·달·단위·기준에서 절반 기준을 지킨다.
--     24시간은 경계에 있는 시점 → 24시간 vs 48시간은 A/B로 정한다.
--     두 끝이 다른 결론을 내서, 진짜 값의 근사로 중간값을 더했다(24-3).
-- ---------------------------------------------------------------------
WITH a AS (
    SELECT hours,
           to_char(ep_start AT TIME ZONE 'UTC', 'MM') AS m,
           pending_bought > 0             AS strict_hit,
           pending_bought = pending_items AS lenient_hit
    FROM cosmetics.alerts
    WHERE pending_items > 0
)
SELECT
    hours,
    ROUND(100.0 * COUNT(*) FILTER (WHERE strict_hit) / COUNT(*), 2)                                   AS strict_all,
    ROUND(100.0 * COUNT(*) FILTER (WHERE strict_hit AND m IN ('10','11','12'))
                / NULLIF(COUNT(*) FILTER (WHERE m IN ('10','11','12')), 0), 2)                         AS strict_early,
    ROUND(100.0 * COUNT(*) FILTER (WHERE strict_hit AND m IN ('01','02'))
                / NULLIF(COUNT(*) FILTER (WHERE m IN ('01','02')), 0), 2)                              AS strict_late,
    ROUND(100.0 * COUNT(*) FILTER (WHERE lenient_hit) / COUNT(*), 2)                                  AS lenient_all,
    ROUND(100.0 * COUNT(*) FILTER (WHERE lenient_hit AND m IN ('10','11','12'))
                / NULLIF(COUNT(*) FILTER (WHERE m IN ('10','11','12')), 0), 2)                         AS lenient_early,
    ROUND(100.0 * COUNT(*) FILTER (WHERE lenient_hit AND m IN ('01','02'))
                / NULLIF(COUNT(*) FILTER (WHERE m IN ('01','02')), 0), 2)                              AS lenient_late,
    ROUND(100.0 * COUNT(*) FILTER (WHERE strict_hit AND m = '10') / NULLIF(COUNT(*) FILTER (WHERE m = '10'), 0), 2) AS s_oct,
    ROUND(100.0 * COUNT(*) FILTER (WHERE strict_hit AND m = '11') / NULLIF(COUNT(*) FILTER (WHERE m = '11'), 0), 2) AS s_nov,
    ROUND(100.0 * COUNT(*) FILTER (WHERE strict_hit AND m = '12') / NULLIF(COUNT(*) FILTER (WHERE m = '12'), 0), 2) AS s_dec,
    ROUND(100.0 * COUNT(*) FILTER (WHERE strict_hit AND m = '01') / NULLIF(COUNT(*) FILTER (WHERE m = '01'), 0), 2) AS s_jan,
    ROUND(100.0 * COUNT(*) FILTER (WHERE strict_hit AND m = '02') / NULLIF(COUNT(*) FILTER (WHERE m = '02'), 0), 2) AS s_feb
FROM a
GROUP BY hours
ORDER BY hours;


-- ---------------------------------------------------------------------
-- 24-3. 알림 단위 중간값 (분석 중 보완)
-- 왜: 엄격·느슨이 같은 결론을 낼 것으로 보고 양 끝만 쟀는데, 24-2에서 다른 결론이 나왔다.
--     알림마다 '남은 상품 중 알아서 산 상품의 비율'을 평균 내면 항상 두 끝 사이에 있어
--     진짜 값의 근사가 된다. 보고서 대표값으로 쓴다(판정은 두 끝 기준 그대로).
-- 결과(%):
--   T    전체    앞(10~12)  뒤(1~2)  10월   11월   12월   1월    2월
--   1    14.22   13.82      14.98    10.75  17.30  14.30  15.47  14.31
--   4    11.33   10.95      12.05    8.40   13.97  11.36  12.43  11.55
--   12   9.23    8.83       9.98     6.73   11.41  9.16   10.40  9.41
--   24   6.62    6.29       7.26     4.73   8.28   6.55   7.60   6.79
--   48   4.66    4.40       5.18     3.31   5.80   4.64   5.52   4.69
--   → 모든 칸이 느슨과 엄격 사이(확인 통과). 전체·앞·뒤 기간과 다섯 달 모두 24시간을 고름.
-- ---------------------------------------------------------------------
WITH a AS (
    SELECT hours,
           to_char(ep_start AT TIME ZONE 'UTC', 'MM') AS m,
           pending_bought::numeric / pending_items    AS share
    FROM cosmetics.alerts
    WHERE pending_items > 0
)
SELECT
    hours,
    ROUND(100 * AVG(share), 2)                                          AS mid_all,
    ROUND(100 * AVG(share) FILTER (WHERE m IN ('10','11','12')), 2)     AS mid_early,
    ROUND(100 * AVG(share) FILTER (WHERE m IN ('01','02')), 2)          AS mid_late,
    ROUND(100 * AVG(share) FILTER (WHERE m = '10'), 2)                  AS oct,
    ROUND(100 * AVG(share) FILTER (WHERE m = '11'), 2)                  AS nov,
    ROUND(100 * AVG(share) FILTER (WHERE m = '12'), 2)                  AS dec,
    ROUND(100 * AVG(share) FILTER (WHERE m = '01'), 2)                  AS jan,
    ROUND(100 * AVG(share) FILTER (WHERE m = '02'), 2)                  AS feb
FROM a
GROUP BY hours
ORDER BY hours;


-- ---------------------------------------------------------------------
-- 24-4. 알림 감소(결론 ②)와 등급 배수(결론 ④)의 기간 확인
-- 왜: D2(sql/18)와 D3 등급(sql/16 16-7)을 한 쿼리로 합쳐 달마다 개수를 뽑고,
--     기간별 비율은 개수를 합친 뒤 나눠 구하려고.
-- 결과(개수): 달  단순 알림  우리 알림  신호있음  그중 삼  신호없음  그중 삼
--   10  149,470  129,538  -       -      -        -
--   11  112,950  88,397   27,012  3,145  61,385   3,034
--   12  92,277   73,720   22,803  2,140  50,917   1,929
--   01  107,288  85,629   25,111  2,688  60,518   2,889
--   02  71,807   58,488   18,795  1,797  39,693   1,516
--   전체 533,792 435,772  93,721  9,770  212,513  9,368  (D2·D3와 같음)
--   → 알림 감소: 앞 17.8% / 뒤 19.5% / 달별 13.3~21.7% (기준 9.2% 이상) → 통과
--     등급 배수: 11~12월 2.40배 / 1~2월 2.32배 / 달별 2.24~2.50배 (기준 1.2배 이상) → 통과
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH ep AS (
    SELECT e.user_id, e.ep, e.ep_start, e.ep_end, e.send_time, e.last_session,
        COUNT(*) FILTER (WHERE p.first_same IS NULL OR p.first_same >= e.send_time) AS simple_items,
        COUNT(*) FILTER (
            WHERE LEAST(p.first_same, p.first_similar, p.first_remove) IS NULL
               OR LEAST(p.first_same, p.first_similar, p.first_remove) >= e.send_time) AS pend,
        COUNT(*) FILTER (
            WHERE (LEAST(p.first_same, p.first_similar, p.first_remove) IS NULL
                OR LEAST(p.first_same, p.first_similar, p.first_remove) >= e.send_time)
              AND LEAST(p.first_same, p.first_similar) < e.send_time + INTERVAL '7 days') AS bought
    FROM cosmetics.alert_episodes e
    JOIN cosmetics.pair_times p
      ON  p.user_id   = e.user_id
      AND p.cart_time >= e.ep_start
      AND p.cart_time <= e.ep_end
    WHERE e.hours = 48
      AND e.send_time < '2020-02-23 00:00:00+00'
    GROUP BY e.user_id, e.ep, e.ep_start, e.ep_end, e.send_time, e.last_session
),
s AS (
    SELECT ep.*,
           to_char(ep.ep_start AT TIME ZONE 'UTC', 'MM') AS m,
           CASE
             WHEN ep.pend = 0 OR ep.ep_start < '2019-11-01 00:00:00+00' THEN NULL
             WHEN EXISTS (SELECT 1 FROM cosmetics.sessions x
                          WHERE x.user_id = ep.user_id
                            AND x.session_start > ep.ep_end
                            AND x.session_start < ep.send_time
                            AND x.user_session <> ep.last_session)
               OR EXISTS (SELECT 1 FROM cosmetics.purchases b
                          WHERE b.user_id = ep.user_id
                            AND b.event_time >= ep.ep_start - INTERVAL '30 days'
                            AND b.event_time <  ep.ep_start)
               THEN true
             ELSE false
           END AS signal
    FROM ep
)
SELECT
    COALESCE(m, '전체')                                              AS m,
    COUNT(*) FILTER (WHERE simple_items > 0)                         AS simple_alerts,
    COUNT(*) FILTER (WHERE pend > 0)                                 AS rule_alerts,
    COUNT(*) FILTER (WHERE signal)                                   AS sig_alerts,
    COUNT(*) FILTER (WHERE signal AND bought > 0)                    AS sig_bought,
    COUNT(*) FILTER (WHERE signal = false)                           AS nosig_alerts,
    COUNT(*) FILTER (WHERE signal = false AND bought > 0)            AS nosig_bought
FROM s
GROUP BY ROLLUP (m)
ORDER BY m;

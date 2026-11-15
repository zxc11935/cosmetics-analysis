-- =====================================================================
-- 06. 분석 순서 0: B1 월별 손님 흐름                  (절차 5단계)
-- 왜: 보고서 첫 장에 "이 몰은 어떤 곳인가"를 보여 주고,
--     나중에 달끼리 비교할 때(연말 효과 등) 기준선으로 쓰려고.
-- 결과:
--              방문      담은 손님   산 손님   담은 비율   산 비율
--   2019-Oct  399,664   133,818     25,762    33.5%       6.4%
--   2019-Nov  368,232   95,939      31,524    26.1%       8.6%
--   2019-Dec  370,154   83,458      25,613    22.5%       6.9%
--   2020-Jan  410,073   92,653      28,220    22.6%       6.9%
--   2020-Feb  391,055   89,269      25,759    22.8%       6.6%
--   → 12월 값이 원본 CSV에서 센 값과 일치.
--     10월은 담은 비율이 유독 높고(33.5%) 산 비율은 가장 낮음(6.4%). 원인 미확인.
--     11월은 산 비율이 가장 높음(8.6%). 원인 미확인.
--     12~2월은 담은 비율 22~23%, 산 비율 6.6~6.9%로 비슷.
-- =====================================================================
SET work_mem = '256MB';

SELECT
    source_file,
    COUNT(DISTINCT user_id)                                          AS visitors,
    COUNT(DISTINCT user_id) FILTER (WHERE event_type = 'cart')       AS carters,
    COUNT(DISTINCT user_id) FILTER (WHERE event_type = 'purchase')   AS buyers,
    ROUND(100.0 * COUNT(DISTINCT user_id) FILTER (WHERE event_type = 'cart')
                / COUNT(DISTINCT user_id), 1)                        AS cart_rate,
    ROUND(100.0 * COUNT(DISTINCT user_id) FILTER (WHERE event_type = 'purchase')
                / COUNT(DISTINCT user_id), 1)                        AS buy_rate
FROM cosmetics.events_raw
GROUP BY source_file
ORDER BY MIN(event_time);

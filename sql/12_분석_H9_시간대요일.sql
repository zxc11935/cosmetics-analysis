-- =====================================================================
-- 12. 분석 순서 5: H9 담은 시간대·요일                 (절차 5단계)
-- 왜: 담은 시간대나 요일에 따라 "어차피 스스로 살 비율(낭비율)"이 다르면,
--     알림 시점을 시간대·요일별로 다르게 잡아야 해서.
-- 결과: 시간대 1.07배, 요일 1.10배 → 1.2배 기준 미달, 채택 안 함(기각).
--       알림 시점은 "담은 뒤 경과 시간"만으로 정하면 된다.
-- =====================================================================


-- ---------------------------------------------------------------------
-- 12-1. 시간대(UTC 4시간 단위)·요일별 비중과 낭비율
-- 왜: pgAdmin은 한국 시간으로 보여 주므로, UTC로 바꾼 뒤 시·요일을 꺼냈다.
--     몰의 현지 시간대를 몰라서 "UTC 몇 시"로만 적는다.
-- 결과:
--   시간대(UTC)   대기 쌍    비중    낭비율        요일   대기 쌍    비중    낭비율
--   00~03시       103,498    4.9%    6.92%         월     314,756    14.9%   7.65%
--   04~07시       288,183    13.7%   7.32%         화     313,452    14.9%   7.43%
--   08~11시       442,173    21.0%   7.58%         수     331,415    15.7%   7.08%
--   12~15시       451,834    21.4%   7.69%         목     305,322    14.5%   7.78%
--   16~19시       510,145    24.2%   7.38%         금     285,245    13.5%   7.79%
--   20~23시       310,975    14.8%   7.54%         토     260,263    12.4%   7.35%
--                                                  일     296,355    14.1%   7.35%
--   → 두 합계 모두 2,106,808 (D1 48시간 대기 쌍과 일치).
--     00~03시는 5% 미만이라 04~07시와 합침(약 7.21%). 최고/최저 1.07배.
--     요일은 금 7.79% / 수 7.08%로 1.10배. 둘 다 기준 미달.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH pending AS (
    SELECT t.cart_time AT TIME ZONE 'UTC' AS cart_utc,
           (LEAST(t.first_same, t.first_similar)
              < t.cart_time + INTERVAL '48 hours' + INTERVAL '7 days') AS wasted
    FROM cosmetics.cart_times t
    WHERE LEAST(t.first_same, t.first_similar, t.first_remove) IS NULL
       OR LEAST(t.first_same, t.first_similar, t.first_remove)
            >= t.cart_time + INTERVAL '48 hours'
),
labeled AS (
    SELECT '1_시간대' AS dim,
           lpad((EXTRACT(HOUR FROM cart_utc)::int / 4 * 4)::text, 2, '0')
             || '~' ||
           lpad((EXTRACT(HOUR FROM cart_utc)::int / 4 * 4 + 3)::text, 2, '0')
             || '시' AS grp,
           wasted
    FROM pending
    UNION ALL
    SELECT '2_요일',
           EXTRACT(ISODOW FROM cart_utc)::int || '_' || to_char(cart_utc, 'Dy'),
           wasted
    FROM pending
)
SELECT
    dim, grp,
    COUNT(*)                                                            AS pending,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (PARTITION BY dim), 1)  AS share_pct,
    ROUND(100.0 * COUNT(*) FILTER (WHERE wasted) / COUNT(*), 2)         AS waste_pct
FROM labeled
GROUP BY dim, grp
ORDER BY dim, grp;

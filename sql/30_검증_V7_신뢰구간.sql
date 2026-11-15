-- =====================================================================
-- 30. 검증 V7: 숫자가 얼마나 흔들릴 수 있나 (95% 신뢰구간, 손님 단위)        (6단계 검증)
-- 왜: 지금까지의 숫자는 "이 5개월 동안 이 몰에서 일어난 값"이다. 다른 기간·다른 손님이었다면
--     조금 달랐을 것이다. 그 흔들림의 크기를 95% 신뢰구간으로 붙인다.
-- 손님 단위로 묶는 이유: 한 손님이 쌍·알림을 여러 개 만들고, 같은 손님의 것끼리는 서로 닮았다.
--     쌍 하나하나를 따로따로인 것처럼 계산하면 범위가 실제보다 좁게 나온다.
--     그래서 손님마다 합계를 낸 뒤, 손님을 한 단위로 보고 계산한다(군집 표준오차).
-- 계산 방법(비율 R = 전체 Y / 전체 N 의 표준오차):
--     손님 i의 기여 f_i = (y_i - R × n_i) / N
--     표준오차 = √( G/(G-1) × Σ f_i² ),  G = 손님 수
--     95% 범위 = 값 ± 1.96 × 표준오차
--     두 값의 차이나 비의 범위는 각 손님의 기여를 같은 식으로 합쳐서 구한다.
-- 통과 기준은 결과 전에 정의서 9-2(V7)에 적었다.
-- 실행일: 2026-11-09
-- =====================================================================


-- ---------------------------------------------------------------------
-- 30-1. 쌍 단위 낭비율과 "절반 기준까지 남은 거리"의 범위 (결론 ①)
-- 왜: D1은 낭비율이 1시간 값의 절반 이하가 되는 가장 이른 T를 고른다.
--     거리 d = (T의 낭비율) - (1시간 낭비율 ÷ 2). d ≤ 0이면 기준 통과.
--     d의 95% 범위가 0을 넘나들면 "그 시점이 기준을 지키는지 데이터로 가를 수 없다(경계)".
--     d의 범위는 T와 1시간 값이 같은 손님에게서 나온다는 점을 반영해 손님마다 합쳐서 구한다.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH t(hours) AS (
    VALUES (1), (3), (4), (6), (10), (12), (24), (48), (72)
),
x AS (
    SELECT c.user_id, t.hours,
           c.cart_time + make_interval(hours => t.hours)               AS send_time,
           LEAST(c.first_same, c.first_similar)                        AS first_buy,
           LEAST(c.first_same, c.first_similar, c.first_remove)        AS first_resolved
    FROM cosmetics.cart_times c
    CROSS JOIN t
),
y AS (
    -- 손님 × T마다 대기 쌍 수(n)와 그중 낭비 수(w)
    SELECT hours, user_id,
           COUNT(*) FILTER (WHERE first_resolved IS NULL OR first_resolved >= send_time)::numeric AS n,
           COUNT(*) FILTER (WHERE (first_resolved IS NULL OR first_resolved >= send_time)
                              AND first_buy < send_time + INTERVAL '7 days')::numeric        AS w
    FROM x
    GROUP BY hours, user_id
),
tot AS (SELECT hours, SUM(n) AS nn, SUM(w) AS ww FROM y GROUP BY hours),
one AS (SELECT y.user_id, y.n AS n1, y.w AS w1 FROM y WHERE hours = 1),
t1  AS (SELECT nn AS nn1, ww AS ww1 FROM tot WHERE hours = 1),
g   AS (SELECT COUNT(*)::numeric AS gg FROM one),
f AS (
    SELECT y.hours,
           (y.w - tot.ww / tot.nn * y.n) / tot.nn                              AS f_r,
           (y.w - tot.ww / tot.nn * y.n) / tot.nn
             - 0.5 * (one.w1 - t1.ww1 / t1.nn1 * one.n1) / t1.nn1              AS f_d
    FROM y
    JOIN tot USING (hours)
    JOIN one USING (user_id)
    CROSS JOIN t1
)
SELECT f.hours,
       ROUND(100 * tot.ww / tot.nn, 2)                                               AS waste,
       ROUND(100 * 1.96 * SQRT(g.gg / (g.gg - 1) * SUM(f.f_r ^ 2)), 2)               AS waste_pm,
       ROUND(100 * (tot.ww / tot.nn - 0.5 * t1.ww1 / t1.nn1), 2)                     AS d,
       ROUND(100 * 1.96 * SQRT(g.gg / (g.gg - 1) * SUM(f.f_d ^ 2)), 2)               AS d_pm
FROM f
JOIN tot USING (hours)
CROSS JOIN t1
CROSS JOIN g
GROUP BY f.hours, tot.ww, tot.nn, t1.ww1, t1.nn1, g.gg
ORDER BY f.hours;
-- waste_pm, d_pm은 ± 값(%p). 95% 범위 = d ± d_pm.
-- 결과(%):  T   낭비율 ±      거리 d ±
--           1   18.86 0.25    9.43 0.12
--           12  12.44 0.21    3.01 0.12
--           24  9.85  0.19    0.42 0.12   ← 0.29 ~ 0.54(반올림 전 0.4153 ± 0.1242), 확실히 기준 밖
--           48  7.48  0.16   -1.95 0.13   ← 확실히 기준 안
--           72  6.12  0.15   -3.31 0.13
--   → 데이터로도 48시간.


-- ---------------------------------------------------------------------
-- 30-2. 알림 단위 엄격·느슨·중간값과 "절반 기준까지 남은 거리"의 범위 (결론 ①③)
-- 왜: 30-1과 같은 계산을 알림 단위로. 손님마다 알림 수(n)와 낭비 합(y)을 낸다.
--     엄격 y = 하나라도 산 알림 수, 느슨 y = 전부 산 알림 수, 중간값 y = 알림마다 산 비율의 합.
--     T마다 알림을 받는 손님이 조금씩 달라서, 어느 T에서든 알림을 받은 손님 전체를 기준으로
--     없는 칸은 0으로 채운다.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH a AS (
    SELECT hours, user_id,
           COUNT(*)::numeric                                          AS n,
           SUM((pending_bought > 0)::int)::numeric                    AS ys,
           SUM((pending_bought = pending_items)::int)::numeric        AS yl,
           SUM(pending_bought::numeric / pending_items)               AS ym
    FROM cosmetics.alerts
    WHERE pending_items > 0
    GROUP BY hours, user_id
),
users AS (SELECT DISTINCT user_id FROM a),
hrs   AS (SELECT DISTINCT hours FROM a),
full_ AS (
    -- 손님 × T 모든 칸, 측정 3개를 세로로 펼침
    SELECT h.hours, u.user_id, m.measure,
           COALESCE(a.n, 0) AS n,
           COALESCE(CASE m.measure WHEN '1_엄격' THEN a.ys WHEN '2_느슨' THEN a.yl ELSE a.ym END, 0) AS y
    FROM users u
    CROSS JOIN hrs h
    CROSS JOIN (VALUES ('1_엄격'), ('2_느슨'), ('3_중간값')) AS m(measure)
    LEFT JOIN a ON a.user_id = u.user_id AND a.hours = h.hours
),
tot AS (SELECT measure, hours, SUM(n) AS nn, SUM(y) AS yy FROM full_ GROUP BY measure, hours),
one AS (SELECT measure, user_id, n AS n1, y AS y1 FROM full_ WHERE hours = 1),
t1  AS (SELECT measure, nn AS nn1, yy AS yy1 FROM tot WHERE hours = 1),
g   AS (SELECT COUNT(*)::numeric AS gg FROM users),
f AS (
    SELECT fu.measure, fu.hours,
           (fu.y - tot.yy / tot.nn * fu.n) / tot.nn                            AS f_r,
           (fu.y - tot.yy / tot.nn * fu.n) / tot.nn
             - 0.5 * (one.y1 - t1.yy1 / t1.nn1 * one.n1) / t1.nn1              AS f_d
    FROM full_ fu
    JOIN tot ON tot.measure = fu.measure AND tot.hours = fu.hours
    JOIN one ON one.measure = fu.measure AND one.user_id = fu.user_id
    JOIN t1  ON t1.measure  = fu.measure
)
SELECT f.measure, f.hours,
       ROUND(100 * tot.yy / tot.nn, 2)                                               AS rate,
       ROUND(100 * 1.96 * SQRT(g.gg / (g.gg - 1) * SUM(f.f_r ^ 2)), 2)               AS rate_pm,
       ROUND(100 * (tot.yy / tot.nn - 0.5 * t1.yy1 / t1.nn1), 2)                     AS d,
       ROUND(100 * 1.96 * SQRT(g.gg / (g.gg - 1) * SUM(f.f_d ^ 2)), 2)               AS d_pm
FROM f
JOIN tot ON tot.measure = f.measure AND tot.hours = f.hours
JOIN t1  ON t1.measure  = f.measure
CROSS JOIN g
GROUP BY f.measure, f.hours, tot.yy, tot.nn, t1.yy1, t1.nn1, g.gg
ORDER BY f.measure, f.hours;
-- 확인: rate가 D3 값(48시간 엄격 5.57, 느슨 3.21, 중간값 4.66)과 같아야 한다.
-- 결과(%): 측정   12시간 거리 d     24시간 거리 d      48시간 값
--          엄격   2.68 ± 0.07       -0.21 ± 0.07       5.57 ± 0.09
--          느슨   1.18 ± 0.06       -0.92 ± 0.06       3.21 ± 0.06
--          중간값 2.12 ± 0.06       -0.49 ± 0.06       4.66 ± 0.07
--   → 확인 통과. 세 측정 모두 데이터로도 24시간.


-- ---------------------------------------------------------------------
-- 30-3. 48시간 알림 감소(결론 ②)와 신호 있음 ÷ 없음(결론 ④)의 범위
-- 왜: ② 감소 = 1 - (우리 알림 ÷ 단순 알림). 손님마다 두 알림 수를 합쳐 비율의 범위를 구한다.
--     ④ 배수 = (신호 있음 낭비율) ÷ (신호 없음 낭비율). 비는 로그를 씌워 범위를 구하고 다시 푼다.
--        같은 손님이 두 무리에 다 들어갈 수 있어서, 두 낭비율이 함께 움직이는 정도(공분산)도 넣는다.
--     신호 정의는 sql/18·25와 같다(11월 이후 구간).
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
),
u AS (
    -- 손님마다 합계
    SELECT user_id,
           COUNT(*) FILTER (WHERE simple_items > 0)::numeric               AS si,   -- 단순 알림
           COUNT(*) FILTER (WHERE pend > 0)::numeric                       AS ri,   -- 우리 알림
           COUNT(*) FILTER (WHERE signal)::numeric                         AS a1,   -- 신호 있음 알림
           COUNT(*) FILTER (WHERE signal AND bought > 0)::numeric          AS b1,
           COUNT(*) FILTER (WHERE signal = false)::numeric                 AS a0,   -- 신호 없음 알림
           COUNT(*) FILTER (WHERE signal = false AND bought > 0)::numeric  AS b0
    FROM s
    GROUP BY user_id
),
k AS (
    SELECT SUM(si) AS S, SUM(ri) AS R, SUM(a1) AS A1, SUM(b1) AS B1,
           SUM(a0) AS A0, SUM(b0) AS B0, COUNT(*)::numeric AS G
    FROM u
),
f AS (
    SELECT (u.ri - k.R / k.S * u.si) / k.S            AS f_red,  -- (우리 ÷ 단순)의 기여
           (u.b1 - k.B1 / k.A1 * u.a1) / k.A1          AS f_p1,   -- 신호 있음 낭비율의 기여
           (u.b0 - k.B0 / k.A0 * u.a0) / k.A0          AS f_p0    -- 신호 없음 낭비율의 기여
    FROM u CROSS JOIN k
),
v AS (
    SELECT k.G / (k.G - 1) * SUM(f_red ^ 2)          AS v_red,
           k.G / (k.G - 1) * SUM(f_p1 ^ 2)           AS v1,
           k.G / (k.G - 1) * SUM(f_p0 ^ 2)           AS v0,
           k.G / (k.G - 1) * SUM(f_p1 * f_p0)        AS c10
    FROM f CROSS JOIN k
    GROUP BY k.G
),
z AS (
    SELECT k.*, v.*,
           k.B1 / k.A1 AS p1, k.B0 / k.A0 AS p0
    FROM k CROSS JOIN v
)
SELECT
    ROUND(100 * (1 - R / S), 2)                                                        AS reduction,
    ROUND(100 * (1 - R / S - 1.96 * SQRT(v_red)), 2)                                    AS red_lo,
    ROUND(100 * (1 - R / S + 1.96 * SQRT(v_red)), 2)                                    AS red_hi,
    ROUND(p1 / p0, 3)                                                                   AS ratio,
    ROUND(EXP(LN(p1 / p0) - 1.96 * SQRT(v1 / p1 ^ 2 + v0 / p0 ^ 2 - 2 * c10 / (p1 * p0))), 3) AS ratio_lo,
    ROUND(EXP(LN(p1 / p0) + 1.96 * SQRT(v1 / p1 ^ 2 + v0 / p0 ^ 2 - 2 * c10 / (p1 * p0))), 3) AS ratio_hi,
    G                                                                                   AS users
FROM z;
-- 확인: reduction 18.36, ratio 2.36(10.42% ÷ 4.41%)과 같아야 한다.
-- 결과: 감소 18.36% (18.25 ~ 18.48), 배수 2.365배 (2.296 ~ 2.435), 손님 380,766명 → 확인 통과, ②④ 통과.
--   (손님 380,766명 = 새로 담은 상품이 있는 48시간 구간을 가진 손님. 그중 알림을 받은 손님은 305,103명, sql/16.
--    반올림 전 값: 배수 2.3648 (2.2963 ~ 2.4354), 감소 18.3630 (18.2483 ~ 18.4776), python/V4_검증값_대조.py)

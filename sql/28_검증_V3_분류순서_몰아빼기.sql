-- =====================================================================
-- 28. 검증 V3-5·V3-6: 결과 분류 순서 바꾸기 / 몰아서 뺀 것을 '끝'으로 안 치기   (6단계 검증)
-- 왜:
--   V3-5 분류 순서: 지금은 "같은 상품 구매 → 같은 카테고리 구매 → 뺐음" 순서라,
--        보내고 7일 안에 그 상품을 빼고 비슷한 상품을 샀어도 '알아서 샀다(낭비)'로 센다.
--        "뺐음"을 같은 카테고리 구매보다 앞에 두면(뺀 상품은 떠난 상품) 결론이 같은지 본다.
--   V3-6 몰아서 빼기: 몇 초 안에 여러 상품이 한꺼번에 빠진 빼기는 상품마다 내린 결정이 아니라
--        장바구니를 비운 것일 수 있다(M5). 이런 빼기를 '끝'으로 치지 않고 계속 알림 대상으로
--        두면 결론이 같은지 본다. 묶는 기준은 M5와 같은 0초·2초·5초.
-- 통과 기준은 결과 전에 정의서 9-2(V3-5, V3-6)에 적었다.
-- 실행 순서: 28-0 → 28-0b → 28-1 → 28-2 → 28-3
-- 실행일: 2026-11-10
-- Python 대조: 원본 CSV에서 같은 정의로 다시 계산해도 모든 결과가 같다(python/V3_몰아빼기_다시계산.py).
-- =====================================================================


-- ---------------------------------------------------------------------
-- 28-0. 작업 테이블: 빼기마다 '몰아서 뺀 빼기였나' 표시
-- 왜: 쌍마다 처음 뺀 빼기가 몰아서 빼기에 속하는지 바로 찾으려고.
--     묶는 방법은 sql/05 5-2와 똑같다. 같은 손님의 빼기를 시간순으로 놓고,
--     바로 앞 빼기와 간격이 기준(0·2·5초) 이하면 같은 묶음으로 잇는다.
--     (손님, 상품, 시각)이 같은 줄은 먼저 하나로 합치고, 간격과 묶음 번호를 같은 순서(시각, 상품 번호)로 잰다.
--     묶음 안에 서로 다른 상품이 2개 이상이면 그 묶음의 빼기는 전부 '몰아서 빼기'.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

DROP TABLE IF EXISTS cosmetics.remove_bursts;
CREATE TABLE cosmetics.remove_bursts AS
WITH r AS (
    -- (손님, 상품, 시각)이 같은 줄은 하나로. 그래야 아래 두 순서가 똑같이 정해진다
    SELECT DISTINCT user_id, product_id, event_time
    FROM cosmetics.removes
),
g AS (
    SELECT user_id, product_id, event_time,
           EXTRACT(EPOCH FROM event_time
               - LAG(event_time) OVER (PARTITION BY user_id ORDER BY event_time, product_id)) AS gap_sec
    FROM r
),
b AS (
    -- 간격이 기준보다 크면 새 묶음 번호를 시작한다(누적 합이 묶음 번호가 된다)
    SELECT user_id, product_id, event_time,
        SUM(CASE WHEN gap_sec IS NULL OR gap_sec > 0 THEN 1 ELSE 0 END) OVER w AS g0,
        SUM(CASE WHEN gap_sec IS NULL OR gap_sec > 2 THEN 1 ELSE 0 END) OVER w AS g2,
        SUM(CASE WHEN gap_sec IS NULL OR gap_sec > 5 THEN 1 ELSE 0 END) OVER w AS g5
    FROM g
    WINDOW w AS (PARTITION BY user_id ORDER BY event_time, product_id
                 ROWS UNBOUNDED PRECEDING)
),
s0 AS (SELECT user_id, g0, COUNT(DISTINCT product_id) >= 2 AS multi FROM b GROUP BY user_id, g0),
s2 AS (SELECT user_id, g2, COUNT(DISTINCT product_id) >= 2 AS multi FROM b GROUP BY user_id, g2),
s5 AS (SELECT user_id, g5, COUNT(DISTINCT product_id) >= 2 AS multi FROM b GROUP BY user_id, g5)
SELECT b.user_id, b.product_id, b.event_time,
       bool_or(s0.multi) AS bulk0,
       bool_or(s2.multi) AS bulk2,
       bool_or(s5.multi) AS bulk5
FROM b
JOIN s0 ON s0.user_id = b.user_id AND s0.g0 = b.g0
JOIN s2 ON s2.user_id = b.user_id AND s2.g2 = b.g2
JOIN s5 ON s5.user_id = b.user_id AND s5.g5 = b.g5
GROUP BY b.user_id, b.product_id, b.event_time;   -- r에서 이미 한 줄씩이라 줄 수는 그대로다

ALTER TABLE cosmetics.remove_bursts ADD PRIMARY KEY (user_id, product_id, event_time);
ANALYZE cosmetics.remove_bursts;


-- ---------------------------------------------------------------------
-- 28-0b. 확인: 몰아서 빼기로 표시된 비율
-- 왜: 28-0이 M5와 같은 방식으로 묶었는지 보려고. M5(상품 기준 11.2% / 42.6% / 56.4%)와
--     세는 단위가 달라(여기는 빼기 줄, M5는 묶음마다 상품 수) 똑같진 않지만,
--     0초 < 2초 < 5초 순서와 크기가 비슷해야 한다.
-- 결과: 빼기 2,985,673줄, 몰아서 빼기 10.0% / 42.5% / 56.2% → M5(10.0% / 42.0% / 56.0%)와 거의 같음(확인 통과).
-- ---------------------------------------------------------------------
SELECT COUNT(*)                                                    AS remove_rows,
       ROUND(100.0 * COUNT(*) FILTER (WHERE bulk0) / COUNT(*), 1)  AS bulk0_pct,
       ROUND(100.0 * COUNT(*) FILTER (WHERE bulk2) / COUNT(*), 1)  AS bulk2_pct,
       ROUND(100.0 * COUNT(*) FILTER (WHERE bulk5) / COUNT(*), 1)  AS bulk5_pct
FROM cosmetics.remove_bursts;


-- ---------------------------------------------------------------------
-- 28-1. 쌍 단위 낭비율(결론 ①): 기본 / 분류 순서 / 몰아서 빼기 0·2·5초
-- 왜: D1과 같은 쌍(cart_times, 7일)에서 정의만 바꿔 추천 시점이 같은지 본다.
--   기본    : 대기 = 발송 때까지 같은 상품·같은 카테고리 구매도, 빼기도 없음
--             낭비 = 발송 뒤 7일 안에 같은 상품 또는 같은 카테고리 상품을 삼
--   분류순서: 대기는 기본과 같다. 낭비에서 '같은 카테고리 구매'는
--             발송 뒤 7일 안에 그 상품을 빼지 않았을 때만 센다
--   몰아Xs  : 처음 뺀 빼기가 X초 기준 몰아서 빼기면 그 빼기를 없던 것으로 친다
--             (그 뒤의 빼기는 보지 않는다. 처음 빼기만 쓰는 지금 정의와 맞춘 단순화)
-- pend_up은 기본보다 대기 쌍이 몇 % 늘었나(몰아서 빼기를 끝으로 안 친 효과의 크기).
-- 결과(낭비율 %):
--   T    기본   분류순서  몰아0초  몰아2초  몰아5초  대기쌍 증가(2초)
--   1    18.86  13.79     18.77    18.55    18.55    8.8
--   24   9.85   6.95      9.79     9.61     9.61     14.3
--   48   7.48   5.24      7.45     7.31     7.32     16.8
--   72   6.12   4.27      6.09     5.98     5.99     18.7
--   → 기본 = D1(확인 통과). 다섯 정의 모두 절반 기준을 처음 지키는 건 48시간.
--     분류순서는 24시간 6.95% vs 기준선 6.90%(1시간 13.79%의 반올림 전 값 ÷ 2)로 겨우 탈락.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH t(hours) AS (
    VALUES (1), (3), (4), (6), (10), (12), (24), (48), (72)
),
x AS (
    SELECT t.hours,
           c.cart_time + make_interval(hours => t.hours)  AS s,
           c.first_same AS fs, c.first_similar AS fsim, c.first_remove AS fr,
           COALESCE(rb.bulk0, false) AS k0,
           COALESCE(rb.bulk2, false) AS k2,
           COALESCE(rb.bulk5, false) AS k5
    FROM cosmetics.cart_times c
    LEFT JOIN cosmetics.remove_bursts rb
           ON rb.user_id = c.user_id AND rb.product_id = c.product_id
          AND rb.event_time = c.first_remove
    CROSS JOIN t
),
y AS (
    SELECT hours,
        -- 대기 여부
        (LEAST(fs, fsim, fr) IS NULL OR LEAST(fs, fsim, fr) >= s)                                         AS p_base,
        (LEAST(fs, fsim, CASE WHEN k0 THEN NULL ELSE fr END) IS NULL
            OR LEAST(fs, fsim, CASE WHEN k0 THEN NULL ELSE fr END) >= s)                                   AS p_b0,
        (LEAST(fs, fsim, CASE WHEN k2 THEN NULL ELSE fr END) IS NULL
            OR LEAST(fs, fsim, CASE WHEN k2 THEN NULL ELSE fr END) >= s)                                   AS p_b2,
        (LEAST(fs, fsim, CASE WHEN k5 THEN NULL ELSE fr END) IS NULL
            OR LEAST(fs, fsim, CASE WHEN k5 THEN NULL ELSE fr END) >= s)                                   AS p_b5,
        -- 낭비 여부
        COALESCE(LEAST(fs, fsim) < s + INTERVAL '7 days', false)                                          AS w_base,
        COALESCE(fs < s + INTERVAL '7 days', false)
          OR (COALESCE(fsim < s + INTERVAL '7 days', false)
              AND (fr IS NULL OR fr >= s + INTERVAL '7 days'))                                              AS w_prio
    FROM x
)
SELECT
    hours,
    ROUND(100.0 * COUNT(*) FILTER (WHERE p_base AND w_base) / COUNT(*) FILTER (WHERE p_base), 2)  AS base,
    ROUND(100.0 * COUNT(*) FILTER (WHERE p_base AND w_prio) / COUNT(*) FILTER (WHERE p_base), 2)  AS prio,
    ROUND(100.0 * COUNT(*) FILTER (WHERE p_b0 AND w_base)   / COUNT(*) FILTER (WHERE p_b0), 2)    AS bulk0,
    ROUND(100.0 * COUNT(*) FILTER (WHERE p_b2 AND w_base)   / COUNT(*) FILTER (WHERE p_b2), 2)    AS bulk2,
    ROUND(100.0 * COUNT(*) FILTER (WHERE p_b5 AND w_base)   / COUNT(*) FILTER (WHERE p_b5), 2)    AS bulk5,
    ROUND(100.0 * COUNT(*) FILTER (WHERE p_b2) / COUNT(*) FILTER (WHERE p_base) - 100, 1)          AS pend_up_b2
FROM y
GROUP BY hours
ORDER BY hours;


-- ---------------------------------------------------------------------
-- 28-2. 알림 단위(결론 ①③): 엄격 / 느슨 / 중간값, 다섯 정의
-- 왜: 알림 단위에서도 정의를 바꿔 추천 시점(24시간)과 알아서 산 비율이 같은지 본다.
--     구간마다 정의별로 '남은 상품 수'와 '그중 알아서 산 수'를 센 뒤, 세로로 펼쳐서 정의별로 묶는다.
--     기본 줄은 alerts 테이블 값(48시간 엄격 5.57%, 느슨 3.21%, 중간값 4.66%)과 같아야 한다.
-- 결과(48시간, %): 정의       알림수   엄격  느슨  중간값
--                  기본       435,772  5.57  3.21  4.66   (확인 통과)
--                  분류순서   435,772  5.08  1.80  3.46
--                  몰아0초    442,499  5.54  3.12  4.60
--                  몰아2초    459,499  5.46  2.86  4.40
--                  몰아5초    466,408  5.42  2.75  4.32
--   → 다섯 정의 모두 엄격·느슨·중간값이 24시간을 고름.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH px AS (
    SELECT e.hours, e.user_id, e.ep, e.send_time AS s,
           p.first_same AS fs, p.first_similar AS fsim, p.first_remove AS fr,
           COALESCE(rb.bulk0, false) AS k0,
           COALESCE(rb.bulk2, false) AS k2,
           COALESCE(rb.bulk5, false) AS k5
    FROM cosmetics.alert_episodes e
    JOIN cosmetics.pair_times p
      ON  p.user_id   = e.user_id
      AND p.cart_time >= e.ep_start
      AND p.cart_time <= e.ep_end
    LEFT JOIN cosmetics.remove_bursts rb
           ON rb.user_id = p.user_id AND rb.product_id = p.product_id
          AND rb.event_time = p.first_remove
    WHERE e.send_time < '2020-02-23 00:00:00+00'
),
py AS (
    SELECT hours, user_id, ep,
        (LEAST(fs, fsim, fr) IS NULL OR LEAST(fs, fsim, fr) >= s)                                         AS p_base,
        (LEAST(fs, fsim, CASE WHEN k0 THEN NULL ELSE fr END) IS NULL
            OR LEAST(fs, fsim, CASE WHEN k0 THEN NULL ELSE fr END) >= s)                                   AS p_b0,
        (LEAST(fs, fsim, CASE WHEN k2 THEN NULL ELSE fr END) IS NULL
            OR LEAST(fs, fsim, CASE WHEN k2 THEN NULL ELSE fr END) >= s)                                   AS p_b2,
        (LEAST(fs, fsim, CASE WHEN k5 THEN NULL ELSE fr END) IS NULL
            OR LEAST(fs, fsim, CASE WHEN k5 THEN NULL ELSE fr END) >= s)                                   AS p_b5,
        COALESCE(LEAST(fs, fsim) < s + INTERVAL '7 days', false)                                          AS w_base,
        COALESCE(fs < s + INTERVAL '7 days', false)
          OR (COALESCE(fsim < s + INTERVAL '7 days', false)
              AND (fr IS NULL OR fr >= s + INTERVAL '7 days'))                                              AS w_prio
    FROM px
),
ep AS (
    SELECT hours, user_id, ep,
        COUNT(*) FILTER (WHERE p_base)            AS n_base,
        COUNT(*) FILTER (WHERE p_base AND w_base) AS b_base,
        COUNT(*) FILTER (WHERE p_base AND w_prio) AS b_prio,
        COUNT(*) FILTER (WHERE p_b0)              AS n_b0,
        COUNT(*) FILTER (WHERE p_b0 AND w_base)   AS b_b0,
        COUNT(*) FILTER (WHERE p_b2)              AS n_b2,
        COUNT(*) FILTER (WHERE p_b2 AND w_base)   AS b_b2,
        COUNT(*) FILTER (WHERE p_b5)              AS n_b5,
        COUNT(*) FILTER (WHERE p_b5 AND w_base)   AS b_b5
    FROM py
    GROUP BY hours, user_id, ep
),
u AS (
    -- 정의 다섯 개를 세로로 펼친다(LATERAL VALUES: 한 줄을 여러 줄로)
    SELECT ep.hours, v.def, v.n, v.b
    FROM ep
    CROSS JOIN LATERAL (VALUES
        ('1_기본',      n_base, b_base),
        ('2_분류순서',  n_base, b_prio),
        ('3_몰아0초',   n_b0,   b_b0),
        ('4_몰아2초',   n_b2,   b_b2),
        ('5_몰아5초',   n_b5,   b_b5)
    ) AS v(def, n, b)
)
SELECT def, hours,
       COUNT(*)                                                   AS alerts,
       ROUND(100.0 * COUNT(*) FILTER (WHERE b > 0) / COUNT(*), 2) AS strict,
       ROUND(100.0 * COUNT(*) FILTER (WHERE b = n) / COUNT(*), 2) AS lenient,
       ROUND(100 * AVG(b::numeric / n), 2)                        AS mid
FROM u
WHERE n > 0                    -- 남은 상품이 있어야 알림이 나간다
GROUP BY def, hours
ORDER BY def, hours;


-- ---------------------------------------------------------------------
-- 28-3. 48시간 알림 감소(결론 ②)와 신호 있음/없음 배수(결론 ④), 다섯 정의
-- 왜: 몰아서 뺀 상품을 계속 대상으로 두면 '이미 끝난 상품'이 줄어 감소가 작아질 수 있다.
--     분류 순서는 발송 때 남은 상품을 바꾸지 않아 ②는 기본과 같고, ④만 바뀔 수 있다.
--     신호(발송 전 다른 접속으로 돌아옴, 또는 최근 30일 구매)는 sql/18·25와 같은 정의, 11월 이후만.
--     기본 줄은 533,792 → 435,772통, 신호 있음 93,721(9,770) / 없음 212,513(9,368)과 같아야 한다.
-- 결과: 정의       단순     우리     감소   신호있음(삼)     신호없음(삼)     배수
--       기본       533,792  435,772  18.4%  93,721(9,770)    212,513(9,368)   2.36배 (확인 통과)
--       분류순서   533,792  435,772  18.4%  93,721(8,832)    212,513(8,580)   2.33배
--       몰아0초    533,792  442,499  17.1%  96,467(9,898)    215,104(9,434)   2.34배
--       몰아2초    533,792  459,499  13.9%  103,124(10,173)  221,867(9,587)   2.28배
--       몰아5초    533,792  466,408  12.6%  105,657(10,267)  224,824(9,655)   2.26배
--   → 감소는 모두 기준(9.2%) 이상, 배수는 모두 기준(1.2배) 이상 → 통과.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH px AS (
    SELECT e.user_id, e.ep, e.ep_start, e.ep_end, e.last_session, e.send_time AS s,
           p.first_same AS fs, p.first_similar AS fsim, p.first_remove AS fr,
           COALESCE(rb.bulk0, false) AS k0,
           COALESCE(rb.bulk2, false) AS k2,
           COALESCE(rb.bulk5, false) AS k5
    FROM cosmetics.alert_episodes e
    JOIN cosmetics.pair_times p
      ON  p.user_id   = e.user_id
      AND p.cart_time >= e.ep_start
      AND p.cart_time <= e.ep_end
    LEFT JOIN cosmetics.remove_bursts rb
           ON rb.user_id = p.user_id AND rb.product_id = p.product_id
          AND rb.event_time = p.first_remove
    WHERE e.hours = 48
      AND e.send_time < '2020-02-23 00:00:00+00'
),
py AS (
    SELECT user_id, ep, ep_start, ep_end, last_session, s,
        (fs IS NULL OR fs >= s)                                                                           AS p_simple,
        (LEAST(fs, fsim, fr) IS NULL OR LEAST(fs, fsim, fr) >= s)                                         AS p_base,
        (LEAST(fs, fsim, CASE WHEN k0 THEN NULL ELSE fr END) IS NULL
            OR LEAST(fs, fsim, CASE WHEN k0 THEN NULL ELSE fr END) >= s)                                   AS p_b0,
        (LEAST(fs, fsim, CASE WHEN k2 THEN NULL ELSE fr END) IS NULL
            OR LEAST(fs, fsim, CASE WHEN k2 THEN NULL ELSE fr END) >= s)                                   AS p_b2,
        (LEAST(fs, fsim, CASE WHEN k5 THEN NULL ELSE fr END) IS NULL
            OR LEAST(fs, fsim, CASE WHEN k5 THEN NULL ELSE fr END) >= s)                                   AS p_b5,
        COALESCE(LEAST(fs, fsim) < s + INTERVAL '7 days', false)                                          AS w_base,
        COALESCE(fs < s + INTERVAL '7 days', false)
          OR (COALESCE(fsim < s + INTERVAL '7 days', false)
              AND (fr IS NULL OR fr >= s + INTERVAL '7 days'))                                              AS w_prio
    FROM px
),
ep AS (
    SELECT user_id, ep, ep_start, ep_end, last_session, s,
        COUNT(*) FILTER (WHERE p_simple)          AS n_simple,
        COUNT(*) FILTER (WHERE p_base)            AS n_base,
        COUNT(*) FILTER (WHERE p_base AND w_base) AS b_base,
        COUNT(*) FILTER (WHERE p_base AND w_prio) AS b_prio,
        COUNT(*) FILTER (WHERE p_b0)              AS n_b0,
        COUNT(*) FILTER (WHERE p_b0 AND w_base)   AS b_b0,
        COUNT(*) FILTER (WHERE p_b2)              AS n_b2,
        COUNT(*) FILTER (WHERE p_b2 AND w_base)   AS b_b2,
        COUNT(*) FILTER (WHERE p_b5)              AS n_b5,
        COUNT(*) FILTER (WHERE p_b5 AND w_base)   AS b_b5
    FROM py
    GROUP BY user_id, ep, ep_start, ep_end, last_session, s
),
sig AS (
    -- 신호는 구간마다 한 번만 계산한다(정의와 상관없음). 11월 전 구간은 NULL
    SELECT ep.*,
        CASE
          WHEN ep.ep_start < '2019-11-01 00:00:00+00' THEN NULL
          WHEN EXISTS (SELECT 1 FROM cosmetics.sessions x
                       WHERE x.user_id = ep.user_id
                         AND x.session_start > ep.ep_end
                         AND x.session_start < ep.s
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
    SELECT sig.n_simple, sig.signal, v.def, v.n, v.b
    FROM sig
    CROSS JOIN LATERAL (VALUES
        ('1_기본',      n_base, b_base),
        ('2_분류순서',  n_base, b_prio),
        ('3_몰아0초',   n_b0,   b_b0),
        ('4_몰아2초',   n_b2,   b_b2),
        ('5_몰아5초',   n_b5,   b_b5)
    ) AS v(def, n, b)
)
SELECT def,
       COUNT(*) FILTER (WHERE n_simple > 0)                    AS simple_alerts,
       COUNT(*) FILTER (WHERE n > 0)                           AS rule_alerts,
       COUNT(*) FILTER (WHERE n > 0 AND signal)                AS sig_alerts,
       COUNT(*) FILTER (WHERE n > 0 AND signal AND b > 0)      AS sig_bought,
       COUNT(*) FILTER (WHERE n > 0 AND signal = false)        AS nosig_alerts,
       COUNT(*) FILTER (WHERE n > 0 AND signal = false AND b > 0) AS nosig_bought
FROM u
GROUP BY def
ORDER BY def;

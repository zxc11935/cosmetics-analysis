-- =====================================================================
-- 09. 분석 순서 2: H6 다시 보러 온 상품                (절차 5단계)
-- 왜: 알림을 보낼 시점(담은 지 48시간)까지 손님이 돌아왔는지, 그 상품을 다시 봤는지에 따라
--     "어차피 스스로 살 비율(낭비율)"이 다른지 보려고.
--     다르면 A/B 테스트에서 그룹을 나눠 효과를 따로 재야 한다.
-- 결과: 정의서 H6. '다시 봄'은 그룹이 너무 작아(4.0%) 따로 채택 못 함.
--       '돌아옴(A+B)'과 '안 돌아옴(C)'은 2.28배 차이, 5개 달 모두 같은 방향 → 채택.
-- =====================================================================


-- ---------------------------------------------------------------------
-- 9-1. 접속 테이블과 조회 테이블
-- 왜: "새 접속을 시작했나", "그 상품을 다시 봤나"를 원본 전체를 뒤지지 않고 빨리 찾으려고.
--     조회 테이블은 H8(담기 전 조회 횟수)에서도 다시 쓴다.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

CREATE TABLE cosmetics.sessions AS
SELECT user_id, user_session, MIN(event_time) AS session_start
FROM cosmetics.events_raw
WHERE user_session IS NOT NULL
GROUP BY user_id, user_session;

CREATE TABLE cosmetics.views AS
SELECT user_id, product_id, user_session, event_time
FROM cosmetics.events_raw
WHERE event_type = 'view';

CREATE INDEX ON cosmetics.sessions (user_id, session_start);
CREATE INDEX ON cosmetics.views    (user_id, product_id, event_time);

ANALYZE cosmetics.sessions;
ANALYZE cosmetics.views;


-- ---------------------------------------------------------------------
-- 9-2. 48시간 대기 쌍마다 그룹 표시를 붙여 저장
-- 왜: 전체 집계와 달별 확인에서 다시 계산하지 않으려고.
--     그룹 기준은 모두 발송 시점(담은 지 48시간)보다 앞의 정보만 쓴다(미래 정보 누수 방지).
--     처음 담은 접속이 빈 쌍은 '다른 접속'을 가릴 수 없어서 뺐다.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

CREATE TABLE cosmetics.h6_pairs AS
WITH base AS (
    SELECT t.user_id, t.product_id, t.cart_time, f.cart_session,
           t.cart_time + INTERVAL '48 hours'                    AS send_time,
           LEAST(t.first_same, t.first_similar)                 AS first_buy,
           LEAST(t.first_same, t.first_similar, t.first_remove) AS first_resolved
    FROM cosmetics.cart_times t
    JOIN cosmetics.cart_first f USING (user_id, product_id)
    WHERE f.cart_session IS NOT NULL
),
pending AS (
    SELECT * FROM base
    WHERE first_resolved IS NULL OR first_resolved >= send_time
)
SELECT p.*,
    to_char(p.cart_time AT TIME ZONE 'UTC', 'YYYY-MM') AS cart_month,
    EXISTS (SELECT 1 FROM cosmetics.views v
            WHERE v.user_id = p.user_id AND v.product_id = p.product_id
              AND v.event_time > p.cart_time AND v.event_time < p.send_time
              AND v.user_session <> p.cart_session)              AS reviewed,
    EXISTS (SELECT 1 FROM cosmetics.sessions s
            WHERE s.user_id = p.user_id
              AND s.session_start > p.cart_time AND s.session_start < p.send_time
              AND s.user_session <> p.cart_session)              AS returned,
    EXISTS (SELECT 1 FROM cosmetics.views v
            WHERE v.user_id = p.user_id AND v.product_id = p.product_id
              AND v.event_time >= p.cart_time + INTERVAL '1 hour'
              AND v.event_time <  p.send_time)                   AS reviewed_1h,
    EXISTS (SELECT 1 FROM cosmetics.sessions s
            WHERE s.user_id = p.user_id
              AND s.session_start >= p.cart_time + INTERVAL '1 hour'
              AND s.session_start <  p.send_time)                AS returned_1h,
    (p.first_buy < p.send_time + INTERVAL '7 days')              AS wasted
FROM pending p;

ANALYZE cosmetics.h6_pairs;


-- ---------------------------------------------------------------------
-- 9-3. 확인
-- 왜: D1의 48시간 대기 쌍(2,106,808)에서 접속이 빈 쌍만 빠졌는지 보려고.
-- 결과: 2,105,345 → 1,463쌍 적음(최대 2,346 안). 정상
-- ---------------------------------------------------------------------
SELECT COUNT(*) FROM cosmetics.h6_pairs;


-- ---------------------------------------------------------------------
-- 9-4. 그룹별 비중과 낭비율
-- 왜: 주 정의와 확인용 정의로 각각 A(다시 봄)·B(돌아왔지만 안 봄)·C(안 돌아옴)를 나눠
--     낭비율이 1.2배 이상 다른지, 그룹이 대기 쌍의 5% 이상인지 보려고.
-- 결과:
--   정의       그룹                 대기 쌍     비중    낭비      낭비율
--   주 정의    A 다시 봄            83,782      4.0%    12,767    15.24%
--   주 정의    B 돌아왔지만 안 봄   716,595     34.0%   79,140    11.04%
--   주 정의    C 안 돌아옴          1,304,968   62.0%   65,726     5.04%
--   확인용     A 다시 봄            72,054      3.4%    12,384    17.19%
--   확인용     B 돌아왔지만 안 봄   560,825     26.6%   70,167    12.51%
--   확인용     C 안 돌아옴          1,472,466   69.9%   75,082     5.10%
--   → A는 5% 미만이라 따로 채택 불가. B와 합친 '돌아옴'은 11.48%(확인용 13.04%),
--     C는 5.04%(5.10%). 2.28배(2.56배) 차이. 두 정의 모두 같은 방향.
-- ---------------------------------------------------------------------
WITH labeled AS (
    SELECT '1_주 정의' AS def,
           CASE WHEN reviewed THEN 'A_다시 봄'
                WHEN returned THEN 'B_돌아왔지만 안 봄'
                ELSE               'C_안 돌아옴' END AS grp,
           wasted
    FROM cosmetics.h6_pairs
    UNION ALL
    SELECT '2_확인용 정의',
           CASE WHEN reviewed_1h THEN 'A_다시 봄'
                WHEN returned_1h THEN 'B_돌아왔지만 안 봄'
                ELSE                  'C_안 돌아옴' END,
           wasted
    FROM cosmetics.h6_pairs
)
SELECT
    def, grp,
    COUNT(*)                                                           AS pending,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (PARTITION BY def), 1) AS share_pct,
    COUNT(*) FILTER (WHERE wasted)                                     AS wasted,
    ROUND(100.0 * COUNT(*) FILTER (WHERE wasted) / COUNT(*), 2)        AS waste_pct
FROM labeled
GROUP BY def, grp
ORDER BY def, grp;


-- ---------------------------------------------------------------------
-- 9-5. 달마다 같은 방향인가
-- 왜: 채택 조건 세 개 중 마지막(달마다 같은 방향)을 확인하려고.
--     행동이 달랐던 10월·11월에서도 같은지 특히 보려고.
-- 결과:
--   정의       달        돌아옴 비중   돌아옴 낭비율   안 돌아옴 낭비율   배수
--   주 정의    2019-10   33.4%         11.54%          4.69%              2.46
--   주 정의    2019-11   39.3%         12.65%          5.88%              2.15
--   주 정의    2019-12   38.3%         10.31%          4.55%              2.26
--   주 정의    2020-01   39.5%         11.91%          5.38%              2.21
--   주 정의    2020-02   40.9%         10.32%          4.37%              2.36
--   확인용     2019-10   26.6%         13.11%          4.75%              2.76
--   확인용     2019-11   31.3%         14.35%          5.89%              2.43
--   확인용     2019-12   29.9%         11.74%          4.63%              2.54
--   확인용     2020-01   31.6%         13.23%          5.52%              2.39
--   확인용     2020-02   31.5%         12.09%          4.39%              2.76
--   → 모든 달, 두 정의 모두 2.15~2.76배로 같은 방향. 채택 확정.
-- ---------------------------------------------------------------------
WITH g AS (
    SELECT cart_month, '1_주 정의' AS def,
           (reviewed OR returned) AS came_back, wasted
    FROM cosmetics.h6_pairs
    UNION ALL
    SELECT cart_month, '2_확인용 정의',
           (reviewed_1h OR returned_1h), wasted
    FROM cosmetics.h6_pairs
),
s AS (
    SELECT def, cart_month,
        COUNT(*) FILTER (WHERE came_back)                AS back_n,
        COUNT(*) FILTER (WHERE came_back AND wasted)     AS back_wasted,
        COUNT(*) FILTER (WHERE NOT came_back)            AS stay_n,
        COUNT(*) FILTER (WHERE NOT came_back AND wasted) AS stay_wasted
    FROM g
    GROUP BY def, cart_month
)
SELECT
    def, cart_month,
    ROUND(100.0 * back_n / (back_n + stay_n), 1)   AS back_share,
    ROUND(100.0 * back_wasted / back_n, 2)         AS back_waste_pct,
    ROUND(100.0 * stay_wasted / stay_n, 2)         AS stay_waste_pct,
    ROUND((1.0 * back_wasted / back_n)
        / NULLIF(1.0 * stay_wasted / stay_n, 0), 2) AS ratio
FROM s
ORDER BY def, cart_month;

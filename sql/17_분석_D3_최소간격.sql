-- =====================================================================
-- 17. 분석 순서 8: D3 짧은 T에서 최소 간격 M             (절차 5단계)
-- 왜: 담고 몇 시간 만에 알림을 보내는 짧은 규칙(T = 1·4·12시간)은 같은 사람에게
--     알림이 자주 갈 수 있다. 알림 사이에 최소 M시간을 두면 덜 자주 가는 대신
--     그동안 새로 담은 상품의 알림이 늦어진다. M(12·24·48시간)마다 둘을 함께 보려고.
--     이번 알림이 언제 나갔는지에 따라 다음 알림이 정해지므로 재귀 쿼리로 순서대로 따라갔다.
-- 결과: 1·4시간 규칙은 어떤 M으로도 스팸 기준(일주일 4통 이상 받는 사람 1% 이하)을 못 맞춤.
--       12시간 규칙은 M=48에서 통과. 24·48시간 규칙은 M 없이 통과(16-6).
-- =====================================================================


-- ---------------------------------------------------------------------
-- 17-1. 알림 구간에 순서 번호와 묶음 정보 붙이기
-- 왜: 재귀 쿼리가 사람마다 구간을 하나씩 따라갈 때, 구간의 원래 발송 예정 시각,
--     새로 담은 상품 수, 묶음이 마지막으로 결론 나는 시각이 필요해서.
--     다시 담기만 한 구간도 타이머를 다시 시작하므로 남겼다.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

CREATE TABLE cosmetics.ep_seq AS
SELECT e.hours, e.user_id, e.ep AS k, e.ep_start, e.ep_end, e.send_time AS due,
       COALESCE(i.items, 0) AS new_items,
       i.max_resolve
FROM cosmetics.alert_episodes e
LEFT JOIN (
    SELECT e2.hours, e2.user_id, e2.ep,
           COUNT(*) AS items,
           MAX(COALESCE(LEAST(p.first_same, p.first_similar, p.first_remove),
                        'infinity'::timestamptz)) AS max_resolve
    FROM cosmetics.alert_episodes e2
    JOIN cosmetics.pair_times p
      ON  p.user_id   = e2.user_id
      AND p.cart_time >= e2.ep_start
      AND p.cart_time <= e2.ep_end
    WHERE e2.hours IN (1, 4, 12)
    GROUP BY e2.hours, e2.user_id, e2.ep
) i ON i.hours = e.hours AND i.user_id = e.user_id AND i.ep = e.ep
WHERE e.hours IN (1, 4, 12);

CREATE INDEX ON cosmetics.ep_seq (hours, user_id, k);
ANALYZE cosmetics.ep_seq;


-- ---------------------------------------------------------------------
-- 17-2. 재귀 쿼리로 알림 규칙 따라가기
-- 왜: "보낼 때가 와도 마지막 알림 뒤 M시간 전이면 기다리고, 기다리는 중에 새로 담으면
--     그 구간까지 한 묶음으로 합친다"는 규칙을 사람마다 순서대로 적용하려고.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

CREATE TABLE cosmetics.alert_sim AS
WITH RECURSIVE m(mh) AS (
    VALUES (12), (24), (48)
),
r AS (
    SELECT s.hours, m.mh, s.user_id, s.k,
           1                  AS grp_id,
           NULL::timestamptz  AS last_send,
           s.due              AS cand,
           s.max_resolve      AS grp_resolve,
           s.new_items        AS grp_items,
           s.due              AS ep_due,
           s.new_items        AS ep_items
    FROM cosmetics.ep_seq s
    CROSS JOIN m
    WHERE s.k = 1
  UNION ALL
    SELECT r.hours, r.mh, r.user_id, s.k,
           CASE WHEN s.ep_start < r.cand THEN r.grp_id ELSE r.grp_id + 1 END,
           CASE WHEN s.ep_start < r.cand THEN r.last_send
                WHEN r.grp_items > 0 AND r.grp_resolve >= r.cand THEN r.cand
                ELSE r.last_send END,
           CASE WHEN s.ep_start < r.cand
                THEN GREATEST(s.due, r.last_send + make_interval(hours => r.mh))
                ELSE GREATEST(s.due,
                       (CASE WHEN r.grp_items > 0 AND r.grp_resolve >= r.cand
                             THEN r.cand ELSE r.last_send END)
                       + make_interval(hours => r.mh)) END,
           CASE WHEN s.ep_start < r.cand
                THEN GREATEST(r.grp_resolve, s.max_resolve) ELSE s.max_resolve END,
           CASE WHEN s.ep_start < r.cand
                THEN r.grp_items + s.new_items ELSE s.new_items END,
           s.due,
           s.new_items
    FROM r
    JOIN cosmetics.ep_seq s
      ON  s.hours   = r.hours
      AND s.user_id = r.user_id
      AND s.k       = r.k + 1
)
SELECT * FROM r;

CREATE INDEX ON cosmetics.alert_sim (hours, mh, user_id, grp_id, k);
ANALYZE cosmetics.alert_sim;


-- ---------------------------------------------------------------------
-- 17-3. T × M마다 결과 정리
-- 왜: 조합마다 알림 수, 스팸 우려(어느 일주일이든 4통 이상 받은 적 있는 사람의 비율),
--     늦게 간 상품의 비율과 평균 지연 시간을 함께 보려고.
--     확인: M이 T 이하면 최소 간격이 걸리지 않으므로 T=12, M=12는 16-6의 T=12와 같아야 한다.
-- 결과:
--   T    M    알림       받는 사람   스팸 우려   일주일 최대   늦게 간 상품   평균 지연
--   1    12   600,113    324,671     3.43%       14            11.04%          6.5시간
--   1    24   583,067    324,671     2.67%        8            15.67%         13.2시간
--   1    48   560,168    324,671     1.36%        4            20.66%         27.9시간
--   4    12   557,930    318,845     2.57%       13             4.53%          3.9시간
--   4    24   548,977    318,845     2.15%        8            10.02%          9.4시간
--   4    48   532,606    318,845     1.13%        4            15.84%         23.5시간
--   12   12   520,459    314,872     1.62%        8             0.00%          -
--   12   24   519,250    314,872     1.54%        7             4.65%          5.0시간
--   12   48   509,415    314,872     0.81%        4            11.02%         19.1시간
--   → 확인 통과(T=12, M=12 = 16-6의 520,459통, 1.62%, 지연 0%).
--     1·4시간 규칙은 M=48로도 기준(1% 이하) 미달. 12시간 규칙은 M=48에서 통과.
--     M=48이면 일주일에 최대 4통이 가능해서, 최소 간격만으로 기준을 확실히 지키려면
--     56시간(일주일 ÷ 3) 이상이 필요하다(계산상 사실).
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

WITH fin AS (
    SELECT DISTINCT ON (hours, mh, user_id, grp_id)
           hours, mh, user_id, grp_id, cand, grp_items, grp_resolve
    FROM cosmetics.alert_sim
    ORDER BY hours, mh, user_id, grp_id, k DESC
),
sent AS (
    SELECT * FROM fin
    WHERE grp_items > 0
      AND grp_resolve >= cand
      AND cand < '2020-02-23 00:00:00+00'
),
n7 AS (
    SELECT s.*,
           COUNT(*) OVER (PARTITION BY hours, mh, user_id ORDER BY cand
                          RANGE BETWEEN CURRENT ROW AND INTERVAL '7 days' FOLLOWING) AS n7
    FROM sent s
),
freq AS (
    SELECT hours, mh,
           COUNT(*)                AS alerts,
           COUNT(DISTINCT user_id) AS people,
           ROUND(100.0 * COUNT(DISTINCT user_id) FILTER (WHERE n7 > 3)
                       / COUNT(DISTINCT user_id), 2) AS over3_pct,
           MAX(n7)                 AS max_7d
    FROM n7
    GROUP BY hours, mh
),
dly AS (
    SELECT a.hours, a.mh,
           SUM(a.ep_items)                                   AS items,
           SUM(a.ep_items) FILTER (WHERE s.cand > a.ep_due)  AS delayed_items,
           SUM(a.ep_items * EXTRACT(EPOCH FROM (s.cand - a.ep_due)) / 3600)
               FILTER (WHERE s.cand > a.ep_due)              AS delay_hours_sum
    FROM cosmetics.alert_sim a
    JOIN sent s USING (hours, mh, user_id, grp_id)
    GROUP BY a.hours, a.mh
)
SELECT
    f.hours, f.mh, f.alerts, f.people, f.over3_pct, f.max_7d,
    ROUND(100.0 * COALESCE(d.delayed_items, 0) / d.items, 2)  AS delayed_items_pct,
    ROUND(d.delay_hours_sum / NULLIF(d.delayed_items, 0), 1)  AS avg_delay_hours
FROM freq f
JOIN dly d USING (hours, mh)
ORDER BY f.hours, f.mh;

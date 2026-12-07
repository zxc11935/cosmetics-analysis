-- 2020년 2월 0원 담기·빼기 행: 같은 상품이 같은 날 / 같은 달 다른 기록에서 정상 가격(>0)으로 나오는가
WITH z AS (
    SELECT event_type, product_id, (event_time AT TIME ZONE 'UTC')::date AS d
    FROM cosmetics.events_raw
    WHERE source_file = '2020-Feb'
      AND event_type IN ('cart', 'remove_from_cart')
      AND price = 0
),
pos AS (
    SELECT product_id, (event_time AT TIME ZONE 'UTC')::date AS d
    FROM cosmetics.events_raw
    WHERE source_file = '2020-Feb' AND price > 0
    GROUP BY 1, 2
),
pos_m AS (
    SELECT DISTINCT product_id
    FROM cosmetics.events_raw
    WHERE source_file = '2020-Feb' AND price > 0
)
SELECT z.event_type                                                   AS 행동,
       COUNT(*)                                                       AS 영원_행,
       COUNT(DISTINCT z.product_id)                                   AS 상품_수,
       ROUND(100.0 * COUNT(m.product_id) / COUNT(*), 1)               AS 같은달_정상가격_있음_행비율,
       ROUND(100.0 * COUNT(p.product_id) / COUNT(*), 1)               AS 같은날_정상가격_있음_행비율
FROM z
LEFT JOIN pos_m m ON m.product_id = z.product_id
LEFT JOIN pos   p ON p.product_id = z.product_id AND p.d = z.d
GROUP BY z.event_type
ORDER BY z.event_type;

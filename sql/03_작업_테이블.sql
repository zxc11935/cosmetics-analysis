-- =====================================================================
-- 03. 작업 테이블                                    (절차 5단계 준비)
-- 왜: 원본 2천만 행을 매번 뒤지는 쿼리가 18분이 넘어도 끝나지 않아서,
--     필요한 부분(처음 담기, 구매, 빼기)만 뽑아 저장하고 색인을 붙였다.
--     이후 분석은 전부 이 테이블을 쓴다. 원본(events_raw)은 건드리지 않는다.
-- 결과: 3-6 확인 쿼리 4,269,263 (04 파일 4-1에서 원본으로 바로 센 값과 같음)
-- =====================================================================


-- ---------------------------------------------------------------------
-- 3-1. 담기 쌍
-- 왜: "손님이 이 상품을 처음 담은 순간"을 모든 분석의 출발점으로 쓰려고.
-- ---------------------------------------------------------------------
CREATE TABLE cosmetics.cart_pairs AS
SELECT user_id, product_id,
       MIN(category_id) AS category_id,
       MIN(event_time)  AS cart_time
FROM cosmetics.events_raw
WHERE event_type = 'cart'
GROUP BY user_id, product_id;


-- ---------------------------------------------------------------------
-- 3-2. 구매 기록
-- 왜: 담은 뒤 샀는지를 빨리 찾으려고.
--     장바구니 없이 바로 산 구매도 여기 들어 있다.
-- ---------------------------------------------------------------------
CREATE TABLE cosmetics.purchases AS
SELECT user_id, product_id, category_id, event_time
FROM cosmetics.events_raw
WHERE event_type = 'purchase';


-- ---------------------------------------------------------------------
-- 3-3. 빼기 기록
-- 왜: 담은 뒤 뺐는지를 빨리 찾으려고.
-- ---------------------------------------------------------------------
CREATE TABLE cosmetics.removes AS
SELECT user_id, product_id, event_time
FROM cosmetics.events_raw
WHERE event_type = 'remove_from_cart';


-- ---------------------------------------------------------------------
-- 3-4. 색인
-- 왜: "이 손님이 이 상품을 이 기간에 샀나/뺐나"를 테이블 전체를 훑지 않고
--     바로 찾게 하려고.
-- ---------------------------------------------------------------------
CREATE INDEX ON cosmetics.purchases (user_id, product_id, event_time);
CREATE INDEX ON cosmetics.purchases (user_id, category_id, event_time);
CREATE INDEX ON cosmetics.removes   (user_id, product_id, event_time);


-- ---------------------------------------------------------------------
-- 3-5. 통계 갱신
-- 왜: 새로 만든 테이블과 색인을 DB가 제대로 활용하게 하려고.
-- ---------------------------------------------------------------------
ANALYZE cosmetics.cart_pairs;
ANALYZE cosmetics.purchases;
ANALYZE cosmetics.removes;


-- ---------------------------------------------------------------------
-- 3-6. 확인
-- 왜: 작업 테이블이 원본에서 바로 센 값과 같은지 보려고.
-- 결과: 4,269,263 → 04 파일 4-1의 cart_pairs 값과 일치
-- ---------------------------------------------------------------------
SELECT COUNT(*)
FROM cosmetics.cart_pairs
WHERE cart_time < '2020-02-23 00:00:00+00';

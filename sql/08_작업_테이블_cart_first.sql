-- =====================================================================
-- 08. 작업 테이블: 처음 담기 (기본 키·제약 설계)      (절차 2단계 마무리 / 5단계 준비)
-- 왜: H6(다시 보러 온 상품)에는 처음 담은 접속이, H10(가격대)에는 담을 때 가격이 필요해서.
--     미뤄 둔 기본 키·제약 설계도 여기서 했다.
--     지금까지 결과가 cart_pairs에서 나왔으니, 재현할 수 있게 cart_pairs는 그대로 두고 새로 만들었다.
-- 결과: 4,479,276쌍. 기본 키와 NOT NULL 제약 모두 에러 없이 걸림.
-- =====================================================================


-- ---------------------------------------------------------------------
-- 8-1. 처음 담은 기록 한 줄씩 저장
-- 왜: 손님 × 상품마다 처음 담은 순간의 접속·가격을 같이 남기려고.
--     같은 초에 같은 상품을 두 번 담은 중복이 있어서, row_id가 작은 줄을 골라
--     몇 번을 다시 돌려도 같은 결과가 나오게 했다.
-- ---------------------------------------------------------------------
SET work_mem = '256MB';

CREATE TABLE cosmetics.cart_first AS
SELECT DISTINCT ON (user_id, product_id)
       user_id, product_id, category_id,
       event_time   AS cart_time,
       user_session AS cart_session,
       price        AS cart_price,
       row_id       AS cart_row_id
FROM cosmetics.events_raw
WHERE event_type = 'cart'
ORDER BY user_id, product_id, event_time, row_id;


-- ---------------------------------------------------------------------
-- 8-2. 기본 키와 제약
-- 왜: "한 줄 = 손님 × 상품 하나"라는 약속을 DB가 지키게 하려고.
--     담은 시각과 카테고리 번호는 비어 있으면 분석이 성립하지 않아서 빈 값을 금지했다.
--     접속(빈 값이 실제로 있음)과 가격(0원·음수가 실제로 있음)은 일부러 제약을 걸지 않았다.
--     현실에 있는 이상값은 데이터로 남기고 분석 규칙으로 거른다.
-- 결과: 모두 에러 없이 적용 → 5개월 처음 담기 기록에 카테고리 번호 빈 값 없음
-- ---------------------------------------------------------------------
ALTER TABLE cosmetics.cart_first ADD PRIMARY KEY (user_id, product_id);
ALTER TABLE cosmetics.cart_first ALTER COLUMN cart_time   SET NOT NULL;
ALTER TABLE cosmetics.cart_first ALTER COLUMN category_id SET NOT NULL;
ALTER TABLE cosmetics.cart_first ALTER COLUMN cart_row_id SET NOT NULL;

ANALYZE cosmetics.cart_first;


-- ---------------------------------------------------------------------
-- 8-3. 확인
-- 왜: 새 테이블이 기존 cart_pairs와 같은 쌍, 같은 시각을 갖는지 보려고.
-- 결과: 4,479,276 / 4,479,276 / 시각 차이 0 / 카테고리 차이 815 / 접속 빈 값 2,346
--   → 쌍과 시각은 완전히 같음.
--     카테고리 차이 815쌍(0.02%)은 같은 상품의 카테고리 번호가 바뀐 적이 있다는 뜻
--     (cart_pairs는 가장 작은 번호, cart_first는 처음 담을 때의 번호). 영향은 미미.
--     접속 빈 값 2,346쌍(0.05%)은 H6 주 정의에서 제외.
-- ---------------------------------------------------------------------
SELECT
    (SELECT COUNT(*) FROM cosmetics.cart_first) AS first_rows,
    (SELECT COUNT(*) FROM cosmetics.cart_pairs) AS pairs_rows,
    (SELECT COUNT(*) FROM cosmetics.cart_first f
       JOIN cosmetics.cart_pairs p USING (user_id, product_id)
      WHERE f.cart_time <> p.cart_time)                    AS time_diff,
    (SELECT COUNT(*) FROM cosmetics.cart_first f
       JOIN cosmetics.cart_pairs p USING (user_id, product_id)
      WHERE f.category_id IS DISTINCT FROM p.category_id)  AS category_diff,
    (SELECT COUNT(*) FROM cosmetics.cart_first
      WHERE cart_session IS NULL)                          AS session_null;

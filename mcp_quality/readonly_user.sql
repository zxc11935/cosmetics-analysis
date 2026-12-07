-- =====================================================================
-- MCP 서버 전용 읽기 전용 계정 (pgAdmin에서 postgres 계정으로 한 번 실행)
-- 왜: 설정 파일에 postgres(관리자) 비밀번호를 적지 않으려고.
--     서버 코드도 읽기 전용 트랜잭션으로 열지만, 계정 자체도 읽기만 되게 막아 두면
--     코드가 잘못돼도 데이터를 바꿀 수 없다(이중 잠금).
-- '여기에_비밀번호'는 본인이 정한 값으로 바꾼다.
-- =====================================================================
CREATE ROLE quality_reader LOGIN PASSWORD '여기에_비밀번호';
GRANT CONNECT ON DATABASE postgres TO quality_reader;  -- 장바구니 DB 이름이 다르면 바꾼다
GRANT USAGE ON SCHEMA cosmetics TO quality_reader;
GRANT SELECT ON cosmetics.events_raw TO quality_reader;

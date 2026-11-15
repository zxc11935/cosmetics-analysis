-- =====================================================================
-- 01. 적재 확인                                      (절차 2단계)
-- 왜: 원본 CSV 5개를 PostgreSQL에 넣은 뒤, 빠지거나 늘거나 깨진 행 없이
--     원본과 똑같이 들어갔는지 확인하려고.
-- 결과: 5개 파일 모두 원본과 일치. 합계 20,692,840행.
-- =====================================================================


-- ---------------------------------------------------------------------
-- 1-0. 테이블 만들기
-- 왜: 원본을 그대로 담을 테이블이 필요해서.
--     row_id는 행마다 고유 번호를 붙여, 나중에 중복 중 어느 행을 남길지
--     같은 작업에서 특정 행을 가리킬 수 있게 하려고.
--     source_file은 행마다 어느 파일에서 왔는지 남기려고(1-1).
-- ※ 처음 만든 문장은 기록이 없어서, 2026-11-06에 pgAdmin(Scripts → CREATE Script)으로
--   현재 상태를 뽑아 넣었다. 그래서 source_file의 기본값이 마지막 적재 때 바꾼
--   '2020-Feb'로 남아 있다(1-6에서 정리함).
-- ※ 원본을 받는 테이블이라 일부러 제약을 느슨하게 뒀다(기본 키, NOT NULL 없음).
--   이상한 행이 있어도 적재가 멈추지 않게 하려는 것이고,
--   키와 제약은 정제 테이블을 만들 때 설계한다.
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS cosmetics.events_raw
(
    row_id bigint NOT NULL GENERATED ALWAYS AS IDENTITY ( INCREMENT 1 START 1 MINVALUE 1 MAXVALUE 9223372036854775807 CACHE 1 ),
    source_file text COLLATE pg_catalog."default" DEFAULT '2020-Feb'::text,
    event_time timestamp with time zone,
    event_type text COLLATE pg_catalog."default",
    product_id bigint,
    category_id bigint,
    category_code text COLLATE pg_catalog."default",
    brand text COLLATE pg_catalog."default",
    price numeric,
    user_id bigint,
    user_session text COLLATE pg_catalog."default"
)

TABLESPACE pg_default;

ALTER TABLE IF EXISTS cosmetics.events_raw
    OWNER to postgres;


-- ---------------------------------------------------------------------
-- 1-1. 파일 이름표를 붙이며 넣기
-- 왜: 5개 파일을 한 테이블에 넣으면서 행마다 어느 파일에서 왔는지 남기려고.
--     문제가 생기면 그 파일의 행만 골라 지우고 다시 넣을 수 있다.
-- 방법: 아래 값을 파일마다 바꿔 실행한 다음, pgAdmin Import/Export Data로
--       해당 CSV를 가져왔다 (CSV, Header 켬, 구분자 쉼표).
-- ---------------------------------------------------------------------
ALTER TABLE cosmetics.events_raw
    ALTER COLUMN source_file SET DEFAULT '2019-Oct';
-- '2019-Nov', '2019-Dec', '2020-Jan', '2020-Feb'로 바꿔 가며 반복


-- ---------------------------------------------------------------------
-- 1-2. 원본 줄 수 세기 (PowerShell)
-- 왜: 적재한 행 수와 맞춰 볼 원본 기준값이 필요해서.
--     첫 줄은 열 이름이라, 나온 숫자에서 1을 뺀 값이 행 수다.
-- ---------------------------------------------------------------------
-- [System.IO.File]::ReadLines("<프로젝트 폴더>\data\raw\2019-Oct.csv") | Measure-Object | Select-Object -ExpandProperty Count
-- (파일 이름만 바꿔 5번 실행)
--
-- 결과(줄 수): 2019-Oct 4,102,284 / 2019-Nov 4,635,838 / 2019-Dec 3,533,287
--              2020-Jan 4,264,753 / 2020-Feb 4,156,683


-- ---------------------------------------------------------------------
-- 1-3. 12월 내용 확인
-- 왜: 행 수가 같아도 날짜나 빈 값이 깨져 들어갔을 수 있어서,
--     기간·손님 수·접속 수까지 원본과 같은지 보려고.
-- ※ 처음엔 12월만 들어 있어서 WHERE 없이 실행했다.
--   5개월이 다 들어간 지금 다시 돌리려면 WHERE를 붙인 이 버전을 쓴다.
-- 결과: 2019-12-01 00:00:00 ~ 2019-12-31 23:59:57 (UTC)
--       3,533,286행 / 손님 370,154 / 접속 839,812 → 원본과 일치
-- ---------------------------------------------------------------------
SELECT
    MIN(event_time)              AS first_event,
    MAX(event_time)              AS last_event,
    COUNT(*)                     AS total_rows,
    COUNT(DISTINCT user_id)      AS users,
    COUNT(DISTINCT user_session) AS sessions
FROM cosmetics.events_raw
WHERE source_file = '2019-Dec';


-- ---------------------------------------------------------------------
-- 1-4. 12월 행동별 건수
-- 왜: 조회·담기·빼기·구매가 원본과 같은 건수로 들어갔는지,
--     행동 이름에 오타나 공백이 섞이지 않았는지 보려고.
-- ※ 1-3과 같은 이유로 WHERE를 붙였다.
-- 결과: view 1,728,331 / cart 927,124 / remove_from_cart 664,655 / purchase 213,176
--       → 원본과 일치, 4종류뿐
-- ---------------------------------------------------------------------
SELECT
    event_type,
    COUNT(*) AS n
FROM cosmetics.events_raw
WHERE source_file = '2019-Dec'
GROUP BY event_type
ORDER BY n DESC;


-- ---------------------------------------------------------------------
-- 1-5. 5개 파일 전체 확인
-- 왜: 파일마다 이름표가 맞게 붙었는지, 자기 달 기간 안에
--     원본 행 수만큼 들어갔는지 한 번에 보려고.
-- 결과: 2019-Oct 4,102,283 / 2019-Nov 4,635,837 / 2019-Dec 3,533,286
--       2020-Jan 4,264,752 / 2020-Feb 4,156,682
--       → 1-2의 줄 수 − 1과 모두 일치. 기간도 각 달 안(UTC). 이름표 빠진 행 없음
-- ---------------------------------------------------------------------
SELECT
    source_file,
    COUNT(*)        AS n,
    MIN(event_time) AS first_event,
    MAX(event_time) AS last_event
FROM cosmetics.events_raw
GROUP BY source_file
ORDER BY MIN(event_time);


-- ---------------------------------------------------------------------
-- 1-6. 적재 후 정리
-- 왜: 적재가 끝났는데 source_file 기본값이 '2020-Feb'로 남아 있으면,
--     나중에 실수로 행을 넣었을 때 2월 파일에서 온 것처럼 잘못 표시된다.
--     기본값을 없애 두면 이름표 없는 행은 NULL로 들어가 바로 눈에 띈다.
--     데이터는 바뀌지 않는다.
-- 결과(2026-11-06): 실행 완료. source_file에 기본값 없음.
-- ---------------------------------------------------------------------
ALTER TABLE cosmetics.events_raw
    ALTER COLUMN source_file DROP DEFAULT;

# 데이터 품질 점검 MCP 서버

정의서 4-2의 품질 규칙 6개는 "매달 데이터가 들어올 때 자동으로 확인한다고 가정한 규칙"이었다. 이 폴더는 그 가정을 실제로 돌아가게 만든 것이다. Claude에게 "n월 데이터 품질 점검해줘"라고 말하면 Claude가 아래 도구로 PostgreSQL을 조회해 경고를 찾고, 경고가 난 달을 행동별로 나눠 원인을 좁힌다.

## 도구

| 도구 | 하는 일 |
|---|---|
| `list_quality_rules` | 규칙 6개와 경고 기준 |
| `check_quality(month)` | 달마다 규칙 6개를 돌려 통과 / 경고 판정. 달을 비우면 다섯 달 전부 |
| `breakdown_by_event(month)` | 한 달을 조회·담기·빼기·구매로 나눠 어느 행동에서 생긴 문제인지 확인 |

- 규칙 정의는 `python/태블로_요약표.py`의 품질 신호등 계산과 같다.
- 규칙 1번(적재 행 수 = 원본 줄 수 − 1)은 원본 CSV를 직접 읽어 센다.
- DB에는 읽기만 한다. 연결을 읽기 전용 트랜잭션으로 열고, 전용 계정(`readonly_user.sql`)도 SELECT만 허용한다.

## 검증

- 같은 데이터에서 기존 스크립트(DuckDB로 CSV 계산)의 `품질_신호등` 결과와 이 서버(PostgreSQL 조회) 결과를 MCP 연결로 받아 30칸(규칙 6개 × 5달)을 대조했다.
- 가짜 데이터 대조(2026-12-07): 30칸 모두 일치. 2월 가격 경고, 1행을 지운 달의 규칙 1번 경고, 쓰기 시도 차단, 없는 달 입력 시 안내를 확인했다.
- 실제 데이터 대조: (설치 뒤 기록)

## 설치 (Windows, Claude Desktop)

1. **패키지 설치** (PowerShell, 이 폴더에서)
   ```
   python -m pip install -r requirements.txt
   ```
2. **읽기 전용 계정 만들기**: pgAdmin에서 `readonly_user.sql`의 비밀번호를 바꿔 실행한다.
3. **Claude Desktop에 서버 등록**: Claude Desktop 설정의 개발자(Developer) 메뉴에서 설정 파일을 열거나, `%APPDATA%\Claude\claude_desktop_config.json`을 직접 연다. 아래를 넣고 경로와 비밀번호를 본인 것으로 바꾼다(경로의 `\`는 `\\`로 두 번 쓴다).
   ```json
   {
     "mcpServers": {
       "cart-quality": {
         "command": "C:\\경로\\python.exe",
         "args": ["C:\\경로\\cosmetics-analysis\\mcp_quality\\server.py"],
         "env": {
           "PGHOST": "localhost",
           "PGPORT": "5432",
           "PGDATABASE": "postgres",
           "PGUSER": "quality_reader",
           "PGPASSWORD": "여기에_비밀번호",
           "RAW_CSV_DIR": "C:\\경로\\data\\raw"
         }
       }
     }
   }
   ```
   - `command`: PowerShell에서 `(Get-Command python).Source`로 나오는 경로
   - `RAW_CSV_DIR`: `2019-Oct.csv` ~ `2020-Feb.csv`가 있는 폴더
   - 설정 파일에 이미 다른 내용이 있으면 `mcpServers` 안에 `cart-quality` 부분만 더한다.
4. Claude Desktop을 완전히 껐다 켠다(트레이 아이콘에서 종료).
5. 새 대화에서 "2020년 2월 데이터 품질 점검해줘"라고 한다.

다섯 달 전부 점검은 2천만 행을 세므로 몇 분 걸릴 수 있다. PostgreSQL이 꺼져 있으면 먼저 켠다.

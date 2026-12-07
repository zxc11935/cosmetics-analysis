"""
장바구니 데이터 품질 점검 MCP 서버

Claude가 쓸 수 있는 도구 3개:
  1. list_quality_rules  : 규칙 6개와 경고 기준
  2. check_quality       : 달마다 규칙 6개를 돌려 통과 / 경고 표를 만든다
  3. breakdown_by_event  : 한 달을 행동별(조회·담기·빼기·구매)로 나눠 경고의 출처를 좁힌다

DB에는 읽기만 한다. 실행: python server.py (Claude Desktop이 알아서 켠다)
"""
from mcp.server.mcpserver import MCPServer
from mcp.server.mcpserver.exceptions import ToolError

import rules

server = MCPServer(
    name="cart-quality",
    instructions=(
        "화장품 쇼핑몰 행동 데이터(2019-10 ~ 2020-02, PostgreSQL cosmetics.events_raw)의 품질을 점검한다. "
        "먼저 check_quality로 달마다 규칙 6개를 보고, 경고가 있으면 breakdown_by_event로 그 달을 행동별로 나눠 "
        "어느 행동에서 생긴 문제인지 확인한 뒤 보고한다. 원인은 데이터로 확인한 것과 추정을 나눠 말한다."
    ),
)


def _month(month: str) -> str:
    """잘못된 달이면 쓸 수 있는 달을 Claude에게 그대로 알려준다."""
    try:
        return rules.normalize_month(month)
    except ValueError as e:
        raise ToolError(str(e)) from e


def _counts(conn, f: str):
    try:
        return rules.count_by_event(conn, f)
    except ValueError as e:
        raise ToolError(str(e)) from e


@server.tool()
def list_quality_rules() -> list[dict]:
    """품질 규칙 6개와 각 규칙의 경고 기준을 돌려준다. 기준값은 2019-10 ~ 2020-02 관측 범위에서 정한 제안값이다."""
    return rules.RULES


@server.tool()
def check_quality(month: str | None = None) -> dict:
    """규칙 6개로 데이터 품질을 점검한다.

    month: '2020-02'처럼 한 달을 주면 그 달만, 비우면 다섯 달 전부를 점검한다.
    달마다 규칙 6개의 값과 판정(통과 / 경고 / 확인 못 함)을 돌려준다.
    다섯 달 전부는 수천만 행을 세므로 몇 분 걸릴 수 있다.
    """
    files = [_month(month)] if month else rules.FILES
    result, warnings = {}, []
    with rules.connect() as conn:
        for f in files:
            judged = rules.judge_month(_counts(conn, f), rules.raw_rows(f))
            m = rules.MONTH[f]
            result[m] = judged
            warnings += [f"{m} {r['번호']}번 {r['규칙']}: {r['값']}" for r in judged if r["판정"] == "경고"]
    return {"점검한 달": list(result), "경고": warnings or ["없음"], "결과": result}


@server.tool()
def breakdown_by_event(month: str) -> dict:
    """한 달의 품질 값을 행동별(조회·담기·빼기·구매)로 나눠 보여준다.

    check_quality에서 경고가 나온 달에 쓴다. 예: 가격 0 이하 비율이 튀었으면
    어느 행동에서 0원 행이 늘었는지 여기서 확인한다.
    """
    f = _month(month)
    with rules.connect() as conn:
        rows = _counts(conn, f)
    return {"달": rules.MONTH[f], "행동별": rules.breakdown(rows)}


if __name__ == "__main__":
    server.run()  # stdio: Claude Desktop이 이 프로그램을 켜고 표준 입출력으로 대화한다

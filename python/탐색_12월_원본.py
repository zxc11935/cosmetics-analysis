# =====================================================================
# 탐색: 12월 원본 CSV 첫 확인                     (절차 2단계, 데이터 고를 때)
# 왜: PostgreSQL에 넣기 전에, 12월 파일 하나로 데이터의 모양과 이상한 점을 먼저 보려고.
# 결과(정의서 4-1·6절 '참고'에 쓴 숫자):
#   행 3,533,286 / 손님 370,154 / 접속 839,812 / 상품 44,624 / 브랜드 252
#   조회 1,728,331 · 담기 927,124 · 빼기 664,655 · 구매 213,176
#   가격 0 이하 7,607 (0원 7,589, 음수 18)
#   구매가 있던 접속 28,894 중 담기 없음 5,291 (18.3%), 조회 없음 7,219 (25.0%)
#   한 달 안에 서로 다른 날 2번 이상 산 손님 2,227명 (구매자의 8.7%)
# 실행: 프로젝트 폴더에서 python python/탐색_12월_원본.py  (duckdb 필요)
# =====================================================================
import duckdb
con=duckdb.connect()
con.execute("create view e as select * from read_csv_auto('data/raw/2019-Dec.csv', header=true)")
def q(s):
    print(con.execute(s).fetchdf().to_string()); print()
q("select count(*) rows, min(event_time) t0, max(event_time) t1, count(distinct user_id) users, count(distinct user_session) sessions, count(distinct product_id) products, count(distinct category_id) cats, count(distinct brand) brands from e")
q("select event_type, count(*) n, round(100.0*count(*)/sum(count(*)) over(),1) pct, count(distinct user_id) users from e group by 1 order by 2 desc")
q("select count(*) filter(where price<=0) nonpos, min(price) mn, quantile_cont(price,0.5) med, avg(price) av, max(price) mx from e")
q("select count(*) filter(where price<0) neg, count(*) filter(where price=0) zero from e")
q("select event_type, round(avg(price),2) av, round(sum(price)) tot from e group by 1")
# purchases per user
q("with p as (select user_id, count(*) n, count(distinct cast(event_time as date)) nd from e where event_type='purchase' group by 1) select count(*) buyers, count(*) filter(where nd>=2) repeat_days, round(100.0*count(*) filter(where nd>=2)/count(*),1) repeat_pct, round(avg(n),2) avg_items, max(n) max_items from p")
q("select count(distinct user_id) total_users, count(distinct user_id) filter(where event_type='cart') carters, count(distinct user_id) filter(where event_type='purchase') buyers from e")
# same product same user dup purchases
q("select count(*) purchases, count(distinct (user_id,product_id)) uniq_user_product from e where event_type='purchase'")
# session-level funnel
q("with s as (select user_session, max((event_type='view')::int) v, max((event_type='cart')::int) c, max((event_type='purchase')::int) p from e group by 1) select count(*) sessions, sum(v) view_s, sum(c) cart_s, sum(p) purch_s, sum(c*p) cart_and_purch from s")
# purchase without cart/view in session
q("with s as (select user_session, max((event_type='view')::int) v, max((event_type='cart')::int) c, max((event_type='purchase')::int) p from e group by 1) select count(*) purch_sessions, count(*) filter(where c=0) no_cart, count(*) filter(where v=0) no_view from s where p=1")
# sessions per user
q("select quantile_cont(n,[0.5,0.9,0.99]) q, max(n) mx from (select user_id, count(distinct user_session) n from e group by 1)")
# top brands by purchase
q("select brand, count(*) n from e where event_type='purchase' group by 1 order by 2 desc limit 8")
# daily counts
q("select cast(event_time as date) d, count(*) n, count(*) filter(where event_type='purchase') p from e group by 1 order by 1")
# hour
q("select extract(hour from event_time) h, count(*) n, count(*) filter(where event_type='purchase') p from e group by 1 order by 1")
# cart-> purchase product-level in same session
q("with c as (select distinct user_session, product_id from e where event_type='cart'), p as (select distinct user_session, product_id from e where event_type='purchase') select count(*) carts, count(p.product_id) bought_same_session from c left join p using(user_session, product_id)")
# remove_from_cart before purchase
q("select count(*) filter(where event_type='remove_from_cart') rm, count(*) filter(where event_type='cart') cart from e")

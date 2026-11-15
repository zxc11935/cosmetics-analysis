# =====================================================================
# A/B 설계 계산: 그룹당 사람 수, 기간, 중간 점검 기준           (8단계 준비, 정의서 10절)
# 왜: 대조군 예상값(sql/23)으로 필요한 사람 수를 구하고,
#     중간에 두 번 결과를 볼 때 우연을 효과로 착각하지 않도록 기준을 미리 정하려고.
# 가정: 유의수준 5% ÷ 3(세 그룹을 각각 대조군과 비교), 검정력 80%, 상대 10% 효과,
#       유입은 실험 가정 기간 2019-11-01 ~ 2020-02-14(약 3.5개월) 동안의 사람 수로 계산.
# 결과(정의서 10절과 같음):
#   그룹당 사람 수: 전체 18,138 / 첫 장바구니 22,784 / 그 밖의 손님 7,484
#   필요한 기간: 약 1.2개월 / 1.8개월 / 3.4개월
#   중간 점검(1.2·1.8·3.4개월) 결론 기준 p < 0.00005 / 0.00097(≈0.001) / 0.0164
#   중간 점검 때문에 더 필요한 사람: 약 0.1% (R = 1.001)
# 방법: 사람 수는 두 비율 비교의 표준 공식. 중간 점검 기준은 O'Brien–Fleming형 소비 함수
#       (Lan–DeMets)를 200만 번 모의실험으로 구했다(난수 seed 1 고정).
# =====================================================================
import numpy as np
from scipy.stats import norm
from scipy.optimize import brentq

alpha = 0.05/3; power = 0.8
za = norm.ppf(1-alpha/2); zb = norm.ppf(power)

def n_needed(p1, rel):
    p2 = p1*(1+rel)
    return (za+zb)**2*(p1*(1-p1)+p2*(1-p2))/(p2-p1)**2

def mde(p1, n):
    f = lambda rel: n_needed(p1, rel) - n
    return brentq(f, 0.001, 5)

inflow = {'first': 179118/3.5, 'other': 30404/3.5, 'all': 209522/3.5}
base = {'first': 0.0876, 'other': 0.2244, 'all': 0.1075}
print("n per group (rel 10%):", [round(n_needed(base[s], 0.10)) for s in ["all","first","other"]])
print("months:", [round(n_needed(base[s], 0.10)*4/inflow[s], 2) for s in ["all","first","other"]])
for months in [1.2, 1.8, 3.4]:
    row = []
    for s in ['all', 'first', 'other']:
        n = inflow[s]*months/4
        row.append(f"{s}: n/group={n:,.0f}, MDE={mde(base[s], n)*100:.1f}%")
    print(months, ' | '.join(row))

# Group-sequential (Lan-DeMets O'Brien-Fleming spending), looks at 1.2, 1.8, 3.4 months
t = np.array([1.2, 1.8, 3.4])/3.4
rng = np.random.default_rng(1)
N = 2_000_000
inc = rng.standard_normal((N, 3)) * np.sqrt(np.diff(np.concatenate([[0], t])))
W = np.cumsum(inc, axis=1)
Z0 = W/np.sqrt(t)
spend = 2*(1-norm.cdf(za/np.sqrt(t)))
alive = np.ones(N, bool); bounds = []; prev = 0
for k in range(3):
    target = spend[k]-prev
    z = np.abs(Z0[alive, k])
    # choose b so that P(alive & |Z|>b) = target
    b = np.quantile(z, 1 - target*N/alive.sum())
    bounds.append(b)
    alive[alive] = z <= b
    prev = spend[k]
print('boundaries (z):', [round(b, 2) for b in bounds], 'fixed z:', round(za, 2))
print('nominal two-sided p at each look:', [f"{2*(1-norm.cdf(b)):.5f}" for b in bounds])

def gs_power(theta):
    Z = (W + theta*t)/np.sqrt(t)
    al = np.ones(N, bool); rej = np.zeros(N, bool)
    for k in range(3):
        hit = al & (np.abs(Z[:, k]) > bounds[k])
        rej |= hit; al &= ~hit
    return rej.mean()
theta0 = za+zb
theta = brentq(lambda th: gs_power(th)-power, theta0*0.9, theta0*1.3)
print('inflation factor R =', round((theta/theta0)**2, 3))

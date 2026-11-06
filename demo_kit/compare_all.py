#!/usr/bin/env python3
"""compare_all.py - the 18 benchmark programs on the 3-stage lab core and on the Tomasulo core (OPT=31); prints the table used in README_DEMO.md.

    python3 demo_kit/compare_all.py            (about 6 minutes on 2 cores - run it BEFORE the demo, not during it)
    python3 demo_kit/compare_all.py bubble sieve crc32 vecadd     only these programs

 lab (RV32I build) | Tomasulo on the SAME RV32I binary (pure microarchitecture effect) | Tomasulo on the RV32IM build (adds hardware MUL/DIV)
All three runs must return the a0 of the host build (benchmarks/expected_a0.txt).
"""
import concurrent.futures as cf, glob, math, os, re, subprocess, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import demo

HERE = demo.HERE
repo = os.path.dirname(HERE)
tom, lab = demo.build_sims(repo, os.path.join(HERE, 'out'))
exp = {l.split()[0]: int(l.split()[1], 16) for l in open(os.path.join(HERE, 'benchmarks', 'expected_a0.txt')) if len(l.split()) >= 2 and not l.startswith('#')}
names = [n for n in sorted(exp) if not sys.argv[1:] or n in sys.argv[1:]]


def job(a):
    vvp, kind, n = a
    return a, demo.simulate(vvp, os.path.join(HERE, 'benchmarks', kind, n), exp[n])


res = {}
with cf.ThreadPoolExecutor(os.cpu_count() or 2) as ex:
    for (vvp, kind, n), r in ex.map(job, [(l, 'rv32i', n) for n in names for l in (lab,)] + [(tom, 'rv32i', n) for n in names] + [(tom, 'rv32im', n) for n in names]):
        res[(vvp == lab, kind, n)] = r
print('%-10s %9s %9s %6s | %9s %6s %6s | %9s %9s %6s %6s' % ('program', 'lab ins', 'lab cyc', 'CPI', 'tom cyc', 'CPI', 'x', 'tomM ins', 'tomM cyc', 'CPI', 'x'))
gi, gm, tot, bad = [], [], [0, 0, 0], 0
for n in names:
    L, Ti, T = res[(True, 'rv32i', n)], res[(False, 'rv32i', n)], res[(False, 'rv32im', n)]
    okk = all(r['a0'] == exp[n] and not r['timeout'] for r in (L, Ti, T)); bad += (not okk)
    xi, xm = L['cycles'] / Ti['cycles'], L['cycles'] / T['cycles']
    gi.append(xi); gm.append(xm); tot[0] += L['cycles']; tot[1] += Ti['cycles']; tot[2] += T['cycles']
    print('%-10s %9d %9d %6.3f | %9d %6.3f %6.2f | %9d %9d %6.3f %6.2f %s' % (n, L['instr'], L['cycles'], L['cycles'] / L['instr'], Ti['cycles'], Ti['cycles'] / Ti['instr'], xi,
          T['instr'], T['cycles'], T['cycles'] / T['instr'], xm, '' if okk else '  <-- WRONG a0 / TIMEOUT'))
g = lambda v: math.exp(sum(map(math.log, v)) / len(v))
print('total cycles: lab %d | Tomasulo same binary %d (%.2fx) | Tomasulo RV32IM %d (%.2fx)' % (tot[0], tot[1], tot[0] / tot[1], tot[2], tot[0] / tot[2]))
print('geometric mean speed-up over the lab core: same binary %.2fx, RV32IM %.2fx   (%d programs, %d wrong)' % (g(gi), g(gm), len(names), bad))
sys.exit(1 if bad else 0)

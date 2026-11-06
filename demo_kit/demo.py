#!/usr/bin/env python3
"""demo.py - change the inputs of a C workload (inputs.h), run it on the 3-stage lab core and on the Tomasulo core, print the results.

    python3 demo_kit/demo.py sort              build + run (workloads: sort fib gcd matmul vec)
    python3 demo_kit/demo.py sort --fpga       also write imem.hex / dmem.hex for Vivado into demo_kit/fpga_files/sort/
    python3 demo_kit/demo.py sort --trace      also print the commit trace of the first 40 instructions on the Tomasulo core (for explaining)
    python3 demo_kit/demo.py list              the workloads

What happens (all of it is done with tools you already used for bench/):
  1. riscv gcc compiles workloads/<name>.c (+ inputs.h) twice:  -march=rv32im  (for the Tomasulo core: real MUL/DIV)
                                                                -march=rv32i   (for the 3-stage lab core: no M, mul/div come from libgcc)
  2. the same C is compiled and run on THIS PC: that is the reference answer (independent of both cores)
  3. iverilog simulates   lab3/ (3-stage pipeline from the lab)   and   rtl/ (Tomasulo, OPT=31, the single-issue core)   with the testbenches
     lab3/tb_lab.v and tb_core/tb_sim.v, which print cycles, instructions and a0.
  4. the table shows both, the speed-up, the answer, and the line the FPGA board would send over the UART.

Needs: python3, a RISC-V gcc (riscv-none-elf- / riscv64-unknown-elf- / riscv32-unknown-elf-), iverilog; gcc for the reference (optional).
The kit lives in the repository root (next to rtl/ and tb_core/). --repo <path> if it lives somewhere else.
"""
import argparse, glob, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
WORKLOADS = {
    'sort':   ('bubble sort of SORT_N numbers',                 'branches, load/store queue, branch prediction + flush'),
    'fib':    ('recursive Fibonacci fib(FIB_N)',                'JAL/JALR calls and returns, stack (the one case where the lab core wins)'),
    'gcd':    ("Euclid's gcd with % (REMU)",                    'the divider (long latency) hidden behind other work'),
    'matmul': ('C = A x B, MM_N x MM_N',                        'the pipelined multiplier, several MULs in flight'),
    'vec':    ('vector add a[i] += b[i], VEC_REPS passes',      'out-of-order overlap of independent iterations (the OoO win)'),
}
PREFIX = {'sort': 'SORT_', 'fib': 'FIB_', 'gcd': 'GCD_', 'matmul': 'MM_', 'vec': 'VEC_'}


def die(msg):
    print('ERROR: ' + msg)
    sys.exit(1)


def run(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, text=True, **kw)


def find_cross():
    env = os.environ.get('CROSS')
    if env: return env
    for p in ('riscv-none-elf-', 'riscv32-unknown-elf-', 'riscv64-unknown-elf-', 'riscv64-linux-gnu-', 'riscv-none-embed-'):
        if shutil.which(p + 'gcc'): return p
    die('no RISC-V gcc on PATH (riscv-none-elf-gcc / riscv64-unknown-elf-gcc ...). Same toolchain as bench/build.sh; or set CROSS=<prefix>.')


def bin_to_hex(binfile, hexfile):
    data = open(binfile, 'rb').read() if os.path.exists(binfile) else b''
    data += b'\0' * (-len(data) % 4)
    words = ['%08x' % int.from_bytes(data[i:i + 4], 'little') for i in range(0, len(data), 4)] or ['00000000']
    open(hexfile, 'w').write('\n'.join(words) + '\n')
    return len(words)


def build(cross, name, arch, outdir):
    """compile workloads/<name>.c -> outdir/imem.hex, dmem.hex  (same flags as bench/build.sh)"""
    os.makedirs(outdir, exist_ok=True)
    elf = os.path.join(outdir, name + '.elf')
    cmd = [cross + 'gcc', '-march=' + arch, '-mabi=ilp32', '-O2', '-Wall', '-Wextra', '-ffreestanding', '-nostdlib', '-nostartfiles', '-static',
           '-fno-pic', '-fno-pie', '-msmall-data-limit=0', '-fno-tree-loop-distribute-patterns', '-fno-stack-protector',
           '-fno-asynchronous-unwind-tables', '-fno-unwind-tables', '-I', HERE, '-T', os.path.join(HERE, 'link.ld'),
           os.path.join(HERE, 'start.S'), os.path.join(HERE, 'workloads', name + '.c')]
    if 'm' not in arch.replace('rv32', ''): cmd.append('-lgcc')
    cmd += ['-o', elf]
    r = run(cmd)
    if r.returncode: die('compile (%s) failed:\n%s' % (arch, r.stderr[-1500:]))
    dis = run([cross + 'objdump', '-d', elf]).stdout
    open(os.path.join(outdir, name + '.dis'), 'w').write(dis)
    bad = re.findall(r'\s(auipc|ecall|ebreak|fence|fence\.i|csr\w+|lr\.w|sc\.w|amo\w+\.w)\s', dis)
    if bad: die('the compiler used instructions the core does not implement (%s): see %s.dis' % (sorted(set(bad)), name))
    for sec, out in ((['-j', '.text'], 'imem'), (['-j', '.rodata', '-j', '.data'], 'dmem')):
        r = run([cross + 'objcopy', '-O', 'binary'] + sec + [elf, os.path.join(outdir, out + '.bin')])
        if r.returncode: die('objcopy failed: ' + r.stderr)
    ni = bin_to_hex(os.path.join(outdir, 'imem.bin'), os.path.join(outdir, 'imem.hex'))
    nd = bin_to_hex(os.path.join(outdir, 'dmem.bin'), os.path.join(outdir, 'dmem.hex'))
    if ni > 1024: die('program has %d words, instruction memory holds 1024' % ni)
    return ni, nd


def host_reference(name, outdir):
    """compile the same C for this PC and run it: the independent answer.  None if there is no host gcc."""
    gcc = shutil.which('gcc') or shutil.which('cc')
    if not gcc: return None
    t = tempfile.mkdtemp(prefix='demo_host_')
    try:
        open(os.path.join(t, 'host.c'), 'w').write('#include <stdio.h>\nint bench_main(void);\nint main(void){printf("0x%08x\\n",(unsigned)bench_main());return 0;}\n')
        r = run([gcc, '-O1', '-w', '-Dmain=bench_main', '-I', HERE, '-c', os.path.join(HERE, 'workloads', name + '.c'), '-o', os.path.join(t, 'b.o')])
        if r.returncode: return None
        r = run([gcc, '-O1', '-c', os.path.join(t, 'host.c'), '-o', os.path.join(t, 'h.o')])
        r = run([gcc, os.path.join(t, 'b.o'), os.path.join(t, 'h.o'), '-o', os.path.join(t, 'host')])
        if r.returncode: return None
        o = run([os.path.join(t, 'host')]).stdout.strip()
        return int(o, 16)
    finally:
        shutil.rmtree(t, ignore_errors=True)


def newest(paths):
    return max((os.path.getmtime(p) for p in paths), default=0)


def build_sims(repo, outdir):
    """compile the two testbenches (cached until a source file changes)"""
    rtl = sorted(glob.glob(os.path.join(repo, 'rtl', '*.v')))
    tb = os.path.join(repo, 'tb_core', 'tb_sim.v')
    if not rtl or not os.path.exists(tb): die('no rtl/*.v or tb_core/tb_sim.v under %s (use --repo <repository root>)' % repo)
    lab = [os.path.join(HERE, 'lab3', f) for f in ('tb_lab.v', 'pipeline.v', 'IF_ID.v', 'execute.v', 'wb.v', 'memory.v')]
    os.makedirs(outdir, exist_ok=True)
    tom, labx = os.path.join(outdir, 'tomasulo_opt31.vvp'), os.path.join(outdir, 'lab3.vvp')
    if not os.path.exists(tom) or os.path.getmtime(tom) < newest(rtl + [tb] + glob.glob(os.path.join(repo, 'rtl', '*.vh'))):
        r = run(['iverilog', '-g2005', '-DPM=3', '-DOPT=31', '-I', os.path.join(repo, 'rtl'), '-o', tom, tb] + rtl)
        if r.returncode: die('iverilog (Tomasulo core) failed:\n' + r.stderr[:1500])
    if not os.path.exists(labx) or os.path.getmtime(labx) < newest(lab + [os.path.join(HERE, 'lab3', 'opcode.vh')]):
        r = run(['iverilog', '-g2005', '-I', os.path.join(HERE, 'lab3'), '-o', labx] + lab)
        if r.returncode: die('iverilog (lab core) failed:\n' + r.stderr[:1500])
    return tom, labx


def simulate(vvp, d, expect, dump=False, trace=False):
    args = ['vvp', vvp, '+imem=' + os.path.join(d, 'imem.hex'), '+dmem=' + os.path.join(d, 'dmem.hex'), '+MAXCYC=3000000']
    if expect is not None: args.append('+EXPECT_A0X=%08x' % expect)
    if dump: args.append('+DUMPMEM')
    if trace: args.append('+TRACE')
    o = run(args, cwd=d).stdout
    g = lambda pat: (re.search(pat, o) or [None, None])[1]
    res = {'raw': o}
    res['cycles'] = int(g(r'cycles\s+:\s+(\d+)') or 0)
    res['instr'] = int(g(r'instructions\s+:\s+(\d+)') or 0)
    a0 = g(r'a0 \(x10\)\s+:.*\(0x([0-9a-fA-F]+)\)')
    res['a0'] = int(a0, 16) if a0 else None
    res['timeout'] = 'TIMEOUT' in o
    m = re.search(r'cond\. branches\s+:\s+(\d+)(?:\s+taken:\s+(\d+))?(?:\s+mispredicted:\s+(\d+))?', o)
    res['branches'] = int(m.group(1)) if m else None
    res['taken'] = int(m.group(2)) if m and m.group(2) else None
    res['mispred'] = int(m.group(3)) if m and m.group(3) else None
    b = g(r'bubble cycles\s+:\s+(\d+)')
    res['bubbles'] = int(b) if b else None
    res['mem'] = [(int(x, 16) // 4, int(v, 16)) for x, v in re.findall(r'\[([0-9a-f]{4})\] = ([0-9a-f]{8})', o)]
    return res


def fmt(x, w=12):
    return str(x).rjust(w)


def inputs_used(name):
    txt = open(os.path.join(HERE, 'inputs.h')).read()
    lines = [l.strip() for l in txt.splitlines() if l.startswith('#define ' + PREFIX[name])]
    return lines


def decode(name, a0):
    if a0 is None: return '-'
    if name == 'sort':   return 'smallest = %d, largest = %d' % (a0 >> 16, a0 & 0xFFFF)
    if name == 'fib':    return 'fib(n) = %d' % a0
    if name == 'gcd':    return 'gcd(A,B) = %d' % (a0 >> 16)
    if name == 'matmul': return 'sum of C = %d' % (a0 - (1 << 32) if a0 & 0x80000000 else a0)
    if name == 'vec':    return 'sum of a[] = %d' % a0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('workload', help='sort | fib | gcd | matmul | vec | list')
    ap.add_argument('--repo', default=os.path.dirname(HERE), help='repository root (rtl/, tb_core/); default: the folder above demo_kit')
    ap.add_argument('--fpga', action='store_true', help='also write imem.hex / dmem.hex for Vivado to demo_kit/fpga_files/<workload>/')
    ap.add_argument('--trace', action='store_true', help='print the first 40 lines of the Tomasulo testbench trace (only if tb_sim.v supports +TRACE)')
    a = ap.parse_args()
    if a.workload == 'list':
        for k, (d, w) in WORKLOADS.items(): print('  %-7s %-40s shows: %s' % (k, d, w))
        return
    name = a.workload
    if name not in WORKLOADS: die('unknown workload "%s": %s' % (name, ', '.join(WORKLOADS)))
    out = os.path.join(HERE, 'out')
    cross = find_cross()
    if not shutil.which('iverilog'): die('iverilog not found on PATH (needed for the simulations)')
    wd = os.path.join(out, name)

    ni_m, nd_m = build(cross, name, 'rv32im', os.path.join(wd, 'rv32im'))
    ni_i, nd_i = build(cross, name, 'rv32i', os.path.join(wd, 'rv32i'))
    ref = host_reference(name, wd)
    tom, lab = build_sims(a.repo, out)
    dump = (name == 'sort')
    T = simulate(tom, os.path.join(wd, 'rv32im'), ref, dump=dump)
    Ti = simulate(tom, os.path.join(wd, 'rv32i'), ref)
    L = simulate(lab, os.path.join(wd, 'rv32i'), ref)

    print()
    print('=' * 94)
    print(' workload: %s   (%s)' % (name, WORKLOADS[name][0]))
    print(' shows   : %s' % WORKLOADS[name][1])
    print(' inputs  : ' + '\n           '.join(inputs_used(name)))
    print('=' * 94)
    print(' reference answer (same C, compiled for this PC): %s' % ('0x%08x   -> %s' % (ref, decode(name, ref)) if ref is not None else 'not available (no host gcc)'))
    print()
    print(' %-30s %14s %20s %20s' % ('', '3-stage lab', 'Tomasulo, same', 'Tomasulo, RV32IM'))
    print(' %-30s %14s %20s %20s' % ('', '(RV32I build)', 'RV32I build', '(hardware MUL/DIV)'))
    print(' ' + '-' * 90)
    rows = [('instructions executed', 'instr'), ('clock cycles', 'cycles')]
    for label, key in rows:
        print(' %-30s %14s %20s %20s' % (label, L[key], Ti[key], T[key]))
    cpi = lambda r: '%.3f' % (r['cycles'] / r['instr']) if r['instr'] else '-'
    print(' %-30s %14s %20s %20s' % ('CPI (cycles / instruction)', cpi(L), cpi(Ti), cpi(T)))
    print(' %-30s %14s %20s %20s' % ('conditional branches', L['branches'], Ti['branches'], T['branches']))
    print(' %-30s %14s %20s %20s' % ('  taken', L['taken'], Ti['taken'], T['taken']))
    print(' %-30s %14s %20s %20s' % ('  bubble cycles / mispredictions', ('%s bubbles' % L['bubbles']) if L['bubbles'] is not None else '-',
                                     '%s flushes' % Ti['mispred'], '%s flushes' % T['mispred']))
    sp = lambda r: '%.2fx' % (L['cycles'] / r['cycles']) if r['cycles'] else '-'
    print(' %-30s %14s %20s %20s' % ('speed-up in cycles vs 3-stage', '1.00x', sp(Ti), sp(T)))
    ok = lambda r: ('PASS' if (ref is None or r['a0'] == ref) and not r['timeout'] and r['a0'] is not None else 'FAIL') + ' (a0=%s)' % ('0x%08x' % r['a0'] if r['a0'] is not None else 'none')
    print(' %-30s %14s %20s %20s' % ('answer a0', '0x%08x' % (L['a0'] or 0), '0x%08x' % (Ti['a0'] or 0), '0x%08x' % (T['a0'] or 0)))
    print(' %-30s %14s %20s %20s' % ('matches the reference?', ok(L).split()[0], ok(Ti).split()[0], ok(T).split()[0]))
    print(' ' + '-' * 90)
    print(' what the FPGA board sends over the UART (first run after programming, OPT=31, 50 MHz):')
    print('     A0=%08X CYC=%08X INS=%08X' % (T['a0'] or 0, T['cycles'], T['instr']))
    print('     -> decoded: %s;  %d cycles / %d instructions = CPI %s' % (decode(name, T['a0']), T['cycles'], T['instr'], cpi(T)))
    print(' program size: %d instruction words (RV32IM) / %d (RV32I);  data words: %d / %d' % (ni_m, ni_i, nd_m, nd_i))
    if dump and T['mem']:
        n = int(re.search(r'#define SORT_N\s+(\d+)', open(os.path.join(HERE, 'inputs.h')).read()).group(1))
        words = [v for (i, v) in sorted(T['mem']) if 0 <= i < n]
        print(' sorted array in data memory after the run: ' + ' '.join(str(v) for v in words))
    print()
    if a.fpga:
        dest = os.path.join(HERE, 'fpga_files', name)
        os.makedirs(dest, exist_ok=True)
        for f in ('imem.hex', 'dmem.hex'): shutil.copy(os.path.join(wd, 'rv32im', f), os.path.join(dest, f))
        print(' FPGA files written: %s' % dest)
        print('   Vivado: set top_fpga parameters IMEM_FILE / DMEM_FILE to the two files (absolute path, forward slashes),')
        print('           Run Synthesis -> Run Implementation -> Generate Bitstream -> Program Device; terminal: 115200 8N1.')
        print('   Expected UART line: A0=%08X CYC=%08X INS=%08X' % (T['a0'] or 0, T['cycles'], T['instr']))
        print()
    bad = [n for n, r in (('lab core', L), ('Tomasulo RV32I', Ti), ('Tomasulo RV32IM', T)) if ok(r).startswith('FAIL')]
    if bad:
        print(' !! MISMATCH / TIMEOUT: %s' % ', '.join(bad))
        sys.exit(2)


if __name__ == '__main__':
    main()

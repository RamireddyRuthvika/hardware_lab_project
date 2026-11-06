# Demo kit: change a C workload's inputs, see the answer, compare 3-stage vs Tomasulo (single core, OPT = 31)

Put the folder `demo_kit/` in the repository root (next to `rtl/`, `tb_core/`, `bench/`). It changes nothing in your design: it only *reads* `rtl/*.v` and `tb_core/tb_sim.v`.

```
python3 demo_kit/demo.py sort          # or: fib  gcd  matmul  vec        (1-2 seconds)
python3 demo_kit/demo.py list
python3 demo_kit/demo.py vec --fpga    # also writes demo_kit/fpga_files/vec/{imem,dmem}.hex for Vivado
python3 demo_kit/compare_all.py        # the 18-program table below (about 6 min: run it BEFORE the demo)
```
Needs: python3, iverilog, a RISC-V gcc (the same one as `bench/build.sh`), and (optional) a host `gcc` for the reference answer.

**To change an input: edit `demo_kit/inputs.h`** (every number is commented there), save, run `demo.py` again. Each run:
RISC-V gcc builds the C twice (RV32IM for the Tomasulo core, RV32I for the lab core) -> the same C is compiled and run on your PC (the reference answer, independent of both cores) -> `iverilog` runs the lab core (`demo_kit/lab3/`) and your Tomasulo core -> a table with instructions, cycles, CPI, branches, the answer, PASS/FAIL, and the exact UART line the board would print.

| workload | what you change in `inputs.h` | `a0` means | what it shows |
|---|---|---|---|
| `sort` | the array (`SORT_N` numbers, 0..65535) | smallest in the upper 16 bits, largest in the lower 16; the sorted array is also printed | branches, load/store queue, prediction and flush. Try sorted vs reverse input |
| `vec` | the two arrays, `VEC_REPS` | sum of `a[]` | **the out-of-order win** (independent iterations overlap) |
| `gcd` | `GCD_A`, `GCD_B`, `GCD_REPS` | upper 16 bits = gcd(A,B) | the divider; hardware DIV vs software divide |
| `matmul` | the matrices `MM_A`, `MM_B` | sum of C | the pipelined multiplier |
| `fib` | `FIB_N` | fib(n) | calls/returns: the one case where the lab core is faster |

---------------------------------------------------------------------------------------------------------------------------------------

## 1. Should you show the UART? Yes. It is your best evidence.

One line per run, from the FPGA, with nothing but a serial terminal (115200, 8N1):

```
A0=00000C28 CYC=00000438 INS=000003F2          (vec, first run after programming; all three fields are HEX)
```
* `A0` = the program's answer (what `main` returned) -> compare with the reference printed by `demo.py` (same C compiled on the PC).
* `CYC` = clock cycles, `INS` = retired instructions -> **CPI = CYC / INS** (0x438 = 1080, 0x3F2 = 1010 -> 1.07). `demo.py` prints the decimal values and the CPI, so you can read them off.
* The same numbers are on the 7-segment display (SW2 = 0: SW1:0 = 00/01 -> a0, 10 -> cycles, 11 -> instructions) and the LEDs. Use UART as the main proof and the display/LEDs for "it is really running":
  slow motion (SW2 = 1, SW4:3 = 10) shows the cycle counter and the flush/branch flags live.
* **Do not press CPU RESET right before you show the number** for programs that change their own data (`bubble`, `sort`, `isort`): the data memory is not cleared, so the second run sorts an already sorted array and prints different `CYC`/`INS` (bubble: 4918 -> 3201 cycles). Same `A0`. If it happens, say it: it is a feature of the board wrapper, and it is correct.
* The line printed by the board for a program is exactly the one `demo.py` predicts (checked here for `vec` in the `tb_top_fpga` simulation: `A0=00000C28 CYC=00000438 INS=000003F2`).

**Changing an input on the FPGA needs a new bitstream** (the hex files are inside the BRAM initialisation). Therefore: do the *live input change in the simulator* (1-2 s, on the laptop), and use the FPGA for the two or three programs you prepared **before** the demo: generate one `.bit` per program in advance (Vivado: set `IMEM_FILE`/`DMEM_FILE`, synthesis, implementation, bitstream, then copy the `.bit` to a safe name), and only press *Program Device* during the demo (about 20 s).

---------------------------------------------------------------------------------------------------------------------------------------

## 2. 4-minute plan

Rehearse it with a timer; this fits 4:00 with ~15 s of slack. Everything is prepared before: terminal open on the Nexys COM port, laptop terminal in the repo root with the last `demo.py` output on screen, `.bit` files saved, a phone video of the board as backup.

| time | show | say (one idea per slide) |
|---|---|---|
| 0:00-0:30 | block diagram | "Lab core = in-order 3-stage RV32I: fetch/decode, execute, write-back; a taken branch costs 2 bubbles, no multiply/divide hardware. We built an **out-of-order, speculative RV32IM core with Tomasulo's algorithm**: Fetch, Issue (decode + rename + dispatch), Execute, Write-result (CDB), Commit (in order)." |
| 0:30-1:15 | **board**: `Program Device` the saved bitstream, terminal shows the UART line; 7-seg shows a0 | "The program is `vec`/`bubble`. Board prints A0, CYC, INS. A0 matches the answer computed on the PC. CPI = CYC / INS = 1.07 (hex 0x438 = 1080 cycles / 0x3F2 = 1010 instructions)." |
| 1:15-2:15 | **laptop**: open `inputs.h`, change 2-3 numbers (e.g. `VEC_REPS`, or the sort array to reverse order), run `demo.py` | "Inputs are in one file. New input, new answer, checked against the PC, in 2 seconds. On the board a new input is a new bitstream, so I run this part in simulation; it is the same RTL." |
| 2:15-3:15 | the **comparison table** of that run (and the 18-program summary slide) | "Same binary: Tomasulo is 1.15x faster (geomean over 18 programs), up to 1.4x, because it overlaps independent work and predicts branches with no bubble. With hardware MUL/DIV (RV32IM) it is 1.8x geomean, 7-13x on multiply/divide code. The cost: `fibrec` is 7 % **slower** (returns are redirected from decode) and IPC cannot exceed 1: single issue." |
| 3:15-3:50 | feature list (Section 3) | "RAT renaming, 4 reservation stations with CDB wake-up, 16-entry ROB with in-order commit and flush on misprediction, load/store queue with forwarding, pipelined MUL, iterative DIV, 2-bit history-table predictor with fast fetch, 5 switchable speed options." |
| 3:50-4:00 | verification slide | "Checked with per-module testbenches, 12,708 random programs in lock-step against a Python RISC-V model, 18 benchmarks against the host compiler, and deliberate-bug (mutation) tests." |

Rules that keep it safe: one idea per sentence; never show more than one table at a time; if the board misbehaves, say "this is the same program in simulation" and carry on with the laptop (the numbers are identical); never improvise a claim about clock frequency unless you have the Vivado timing report in front of you.

---------------------------------------------------------------------------------------------------------------------------------------

## 3. What changed from the 3-stage lab core to the Tomasulo core (and how you can *observe* it)

| | 3-stage lab core | Tomasulo core (OPT = 31) | Where you see it |
|---|---|---|---|
| execution order | in order | **out of order**: an instruction issues as soon as its operands arrive (reservation stations + common data bus) | `vec`, `ilp4`: CPI 1.0-1.07 vs 1.2-1.3 |
| data hazards | stalls / forwarding in order | **register renaming** (RAT) removes WAR/WAW; operands are tags, wake-up by CDB broadcast, back-to-back ALU via bypass | dependent chains run one per cycle |
| branches | resolved in EX, **2 bubbles per taken branch** (`bubble cycles` row) | **speculation**: 2-bit history table (64 entries) predicts, fast fetch redirects with no bubble; wrong guess -> flush at commit (`flushes` row) | sorted vs reverse-sorted input in `sort`: 868 vs 1104 cycles |
| correctness of speculation | n/a | **ROB** (16 entries): results retire in order; registers and memory are written only at commit; wrong-path work never becomes visible | `sort` takes 57 flushes and still returns the right answer |
| memory | one access in EX | **load/store queue** (4+4): address calc, store-to-load forwarding, stores written at commit | stores never appear on the wrong path |
| multiply/divide | none (software routines from libgcc: `matmul` executes 1405 instructions vs 596) | **RV32M**: 4-stage pipelined multiplier (DSP), iterative divider (4 bits/cycle) | `matmul`, `gcd`: 2.4-4.8x here, 7-13x on the benchmarks |
| width | 1 | 1 (single dispatch, single commit, one CDB) | IPC <= 1 on both |
| the price | small | much more logic (renaming, 4 RS, ROB, LSQ, arbiter), a flush costs several cycles, JALR costs 2 bubbles | `fib`: 0.93x |

### Measured on all 18 benchmarks (cycles; every run returned the host-compiled `a0`; produced by `compare_all.py`)

| program | lab CPI | Tomasulo CPI (same RV32I binary) | speed-up, same binary | speed-up with RV32IM (HW mul/div) |
|---|---|---|---|---|
| bubble | 1.479 | 1.425 | 1.04x | 1.04x |
| collatz | 1.377 | 1.235 | 1.12x | 1.12x |
| crc32 | 1.062 | 1.019 | 1.04x | 1.04x |
| divgcd | 1.494 | 1.428 | 1.05x | **7.63x** |
| fibrec | 1.266 | 1.366 | **0.93x** | 0.93x |
| fill | 1.431 | 1.004 | 1.42x | 1.42x |
| fir5 | 1.148 | 1.004 | 1.14x | 1.14x |
| ilp4 | 1.226 | 1.014 | 1.21x | 1.21x |
| isort | 1.302 | 1.032 | 1.26x | 1.26x |
| lsearch | 1.476 | 1.023 | 1.44x | 1.44x |
| matmul | 1.384 | 1.236 | 1.12x | **7.58x** |
| matmul16 | 1.427 | 1.327 | 1.08x | **8.07x** |
| modexp | 1.503 | 1.323 | 1.14x | **13.22x** |
| queens | 1.171 | 1.137 | 1.03x | 1.03x |
| sieve | 1.360 | 1.081 | 1.26x | 1.26x |
| strsearch | 1.301 | 1.174 | 1.11x | 1.11x |
| vecadd | 1.231 | 1.007 | 1.22x | 1.22x |
| wordcount | 1.296 | 1.092 | 1.19x | 1.19x |
| **geometric mean** | | | **1.15x** | **1.83x** |
| **total cycles** | 1,355,119 | 1,229,006 | 1.10x | **2.63x** (514,466 cycles) |

How to say it honestly: *"Out-of-order + speculation alone gives about 15 % fewer cycles than the in-order core on the same binary (up to 44 %); adding the M extension in hardware is what gives the large factors. Our core is single-issue, so CPI cannot go below 1; vecadd/fill/fir5 reach 1.00."* Do **not** say "5-stage is faster everywhere" (fibrec is not) and do not quote a speed-up in *time* unless you have Fmax for both cores: these are **cycle** counts.

---------------------------------------------------------------------------------------------------------------------------------------

## 4. Module cheat-sheet (spend your time here: each row is a viva question)

Read the file, find the signal named in the last column on the waveform, be able to say the sentence.

| module (file) | the sentence | point at |
|---|---|---|
| fetch `ifetch.v` | PC + 4-entry instruction queue; predicts at the moment the word arrives from imem; predicted-taken branch/JAL presents its target to imem in the same cycle (no bubble); a flush from commit redirects it | `flush_valid`, `flush_pc`, `iq_pred` |
| decoder `decoder.v` | combinational RV32IM decode; AUIPC/ECALL/FENCE are illegal -> the core halts | `imm`, `use_imm`, `fu_class`, `illegal` |
| issue `id_stage.v` | per instruction: read operands (regfile / ROB value / same-cycle CDB / else wait on a tag), rename the destination in the RAT, allocate a ROB entry, write into an RS or the LSQ; JAL/JALR are handled here | `dispatch_go` (= queue valid & ~rob_full & ~dest_full & ~jalr_wait & ~flush), `rob_tail_tag` |
| RAT `rat.v` | register -> ROB tag of its latest writer; cleared at commit only if the tag still matches; flushed all at once | `rs1_busy`, `rs1_tag`, `rat_clr_en` |
| reservation station `rs.v` | holds an instruction until both operands are present; snoops the CDB; issues the oldest ready one; freed at issue | `disp_src1_rdy`, `cdb_tag`, `issue_valid`, `rs_full` |
| ALU / MUL / DIV | ALU 1 cycle (and branch compare); MUL 4-stage pipeline; DIV iterative, one at a time | `issue_valid`, `out_valid`, `out_tag`, `cdb_grant` |
| CDB `cdb.v` | **one** result per cycle; arbiter picks the oldest instruction (distance to the ROB head); losers hold their result | `grant`, `cdb_valid`, `cdb_tag`, `cdb_data` |
| ROB `rob.v` | circular buffer of 16: tag = index; stores result, exception, predicted/actual branch outcome | `rob_tail_tag`, `rob_full`, `head_valid`, `head_tag` |
| commit `commit.v` | retires the head only when done: writes the register, a store writes dmem, a branch whose outcome differs from the prediction raises the flush | `flush_valid`, `flush_pc`, `rf_we`, `st_commit` |
| LSQ `lsq.v` | 4 loads + 4 stores; address = base + offset; a load takes data from an older store to the same address; stores go to memory only at commit | `fwd[]` (inside `lsq.v`), `dmem_we` |
| predictor | 64 two-bit counters indexed by `pc[7:2]`, read at fetch, trained at commit | `iq_pred`, `PRED_MODE` |
| `OPT` bits (default 31) | 1 back-to-back ALU, 2 fused address generation, 4 early load wake-up, 8 fast fetch, 16 oldest-first CDB. `OPT = 0` = the original slower timing | `core.v` parameter |

**Likely questions, short answers**
* *Why is it only ~15 % faster, not 2x?* Single issue: IPC <= 1 and the lab core already runs at CPI 1.0-1.5. Out-of-order helps only where there is latency to hide (loads, MUL/DIV, branch bubbles).
* *Why does a mispredict cost so much?* Branches are resolved at commit, so the whole machine is flushed and refilled (selective squash with RAT checkpoints would be the next step).
* *Why is `fibrec` slower?* Returns are JALR; the target depends on a register, so it is redirected from the issue stage (2 bubbles). A return-address stack would fix it.
* *How do you know speculation is correct?* Registers and memory change only at commit; lock-step test against a Python model of RV32IM: same register writes in the same order (12,708 programs, 14 configurations).
* *What is `OPT`?* five independent speed-ups, each verified on and off; 31 is the verified single-issue configuration.
* *Is the board result trustworthy?* `A0` equals the checksum of the same C compiled and run on the PC; `CYC`/`INS` equal the simulation.
* *Clock frequency?* Quote only your Vivado timing report (WNS at the clock you used). Cycle counts alone prove nothing about speed.

If your repository still contains the dual-issue files (`id_pair.v`, `ifetch2.v`, OPT bits 5-8): with `OPT = 31` they are inactive. Either leave them out of the submitted tree or be ready to explain them: whatever is in the repo can be asked.

---------------------------------------------------------------------------------------------------------------------------------------

## 5. Checklist the evening before

1. `python3 demo_kit/demo.py vec` and `sort`: all rows PASS. `python3 demo_kit/compare_all.py` (6 min): "0 wrong".
2. Pick the FPGA programs (e.g. `bubble` or `vec`, plus one with MUL/DIV such as `matmul`/`divgcd`); build each bitstream once, copy the `.bit` files, test *Program Device* + the terminal.
3. Write down for each program the three expected UART values (hex) and their decimal values. `demo.py <name> --fpga` prints the line.
4. Terminal font large; record a 1-minute phone video of the board running as a fallback.
5. Rehearse the 4 minutes twice with a timer; cut a sentence rather than speak faster.

## Limits (be upfront about them)
* Only simulation numbers (cycles). The kit has not been run on your PC; it was run here with Icarus Verilog and `riscv64-unknown-elf-gcc` 13.2 (your `bench/build.sh` toolchain gives the same hex format).
* `demo_kit/lab3/` is the lab pipeline (`pipeline.v`, `IF_ID.v`, `execute.v`, `wb.v`, `memory.v`) with the four port connections of `pipeline.v` completed as described in `lab/README.md`. It has the known SRA/SRAI issue of the lab `execute.v` (arithmetic right shift of a negative number); none of these workloads uses it.
* The workload C files are small on purpose (30-60 instructions of code) so you can explain every line.

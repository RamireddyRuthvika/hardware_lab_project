/* inputs.h  -  THE FILE YOU EDIT.   Every number the demo workloads compute from lives here.
 *
 *   1. change a number below            (keep the braces and commas)
 *   2. python3 demo_kit/demo.py sort    (or fib / gcd / matmul)   - builds the C, runs it on both cores, prints the answer
 *
 * The answer ("a0", the value main() returns) is checked against the same C program compiled for your PC, so a wrong answer is caught.
 * For the FPGA: python3 demo_kit/demo.py sort --fpga   writes imem.hex / dmem.hex for Vivado (a changed input needs a new bitstream).
 */

/* ---- sort  (sort.c): bubble sort, ascending ------------------------------------------------------------------------------------
 *  SORT_N numbers, each 0..65535.  Give EXACTLY SORT_N numbers (fewer are padded with 0, more is a compile error).  Max 64.
 *  a0 = (smallest << 16) | largest      e.g. 0x0002FDE8  = smallest 2, largest 65000.     The sorted array itself is printed too.
 *  Shows: data-dependent branches, load/store queue, branch prediction and the flush on a mispredicted branch.
 *  Try:  already sorted input (few mispredictions)  vs.  reverse-sorted input (many).                                              */
#define SORT_N    16
#define SORT_DATA { 912, 45, 700, 3, 65000, 18, 18, 333, 4096, 77, 2, 1000, 59, 6000, 12, 801 }

/* ---- fib  (fib.c): recursive Fibonacci -----------------------------------------------------------------------------------------
 *  FIB_N = 0..24.   a0 = fib(FIB_N).     Shows: JAL / JALR (calls and returns), stack loads and stores. JALR (the return) is redirected from the decode stage and costs 2 fetch bubbles (no return-address stack): this is the one place where the 3-stage core is faster.
 *  Try:  FIB_N 10, 12, 14 - cycles grow about 1.6x per +1 in n.                                                                    */
#define FIB_N     12

/* ---- gcd  (gcd.c): Euclid's algorithm with the % operator (REMU instruction) ----------------------------------------------------
 *  GCD_A, GCD_B = 1..65535.  The program also does GCD_REPS more gcds of (A+r, B+r) so that the divider is busy for a while.
 *  a0 = (gcd(A,B) << 16) | (sum of the other gcds & 0xFFFF).   So the upper 4 hex digits of a0 are the gcd you asked for.
 *  Shows: the DIV/REM unit (iterative, long latency) - the core keeps issuing independent instructions around it.
 *  Try:  GCD_A 1071, GCD_B 462  -> gcd 21.                                                                                           */
#define GCD_A     1071
#define GCD_B     462
#define GCD_REPS  40

/* ---- matmul  (matmul.c): C = A x B, MM_N x MM_N matrices of small signed numbers (-100..100) ------------------------------------
 *  MM_N*MM_N numbers for each of MM_A and MM_B, row by row.  MM_N = 2..8.   a0 = sum of all entries of C (signed).
 *  Shows: the pipelined multiplier (MUL, 4 stages, DSP blocks) - several MULs in flight at once.
 *  Try:  A = identity matrix  -> C = B, so a0 = the sum of B.                                                                       */
#define MM_N      4
#define MM_A { 1, 2, 3, 4,   5, 6, 7, 8,   -1, -2, -3, -4,   9, 0, 1, 2 }
#define MM_B { 2, 0, 1, 3,   1, 4, 0, 2,    5, 1, 2, 0,      3, 3, 1, 1 }

/* ---- vec  (vec.c): a[i] += b[i] for VEC_N elements, repeated VEC_REPS times (a vector add) -------------------------------------
 *  VEC_N numbers in each of VEC_A and VEC_B (any 32-bit values, max 128), VEC_REPS passes.   a0 = sum of all a[i] after the last pass.
 *  Shows: the OUT-OF-ORDER win.  The iterations are independent, so loads, adds and stores of different iterations overlap, and the
 *  loop branch is predicted with no bubble (history table + fast fetch).  This is where the Tomasulo core beats the 3-stage core
 *  on the SAME binary.   Try:  VEC_REPS 1 / 8 / 32 - the speed-up stays, the cycle count scales.                                      */
#define VEC_N     16
#define VEC_REPS  8
#define VEC_A { 1, 2, 3, 4, 5, 6, 7, 8,   9, 10, 11, 12, 13, 14, 15, 16 }
#define VEC_B { 10, 20, 30, 40, 50, 60, 70, 80,   1, 1, 1, 1, 2, 2, 2, 2 }

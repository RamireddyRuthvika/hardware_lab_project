
#!/usr/bin/env bash
# build.sh <benchmark> : compile bench/<benchmark>.c into build/<benchmark>/imem.hex and dmem.hex
#
#   bash build.sh bubble                      (benchmarks: bubble sieve crc32 fibrec matmul divgcd modexp matmul16)
#   ARCH=rv32i bash build.sh bubble           (RV32I only, for a core without M; mul/div need libgcc)
#   OPT=-O1 bash build.sh bubble              (optimisation level, default -O2)
#   CROSS=riscv-none-elf- bash build.sh ...   (toolchain prefix, normally found by itself)
#   DEST=/path/to/folder bash build.sh ...    (also copy imem.hex and dmem.hex there; the folder is created if missing)
#
# Needs: a RISC-V gcc/binutils (see README.md) and a normal bash (Git Bash is fine). No python, no make.
set -eu
 
HERE="$(cd "$(dirname "$0")" && pwd)"
NAME="${1:-}"
[ -n "$NAME" ] || { echo "usage: ./build.sh <benchmark>   (bubble sieve crc32 fibrec matmul divgcd modexp matmul16)"; exit 1; }
[ -f "$HERE/$NAME.c" ] || { echo "no such benchmark: $HERE/$NAME.c"; exit 1; }
ARCH="${ARCH:-rv32im}"
OPT="${OPT:--O2}"
OUT="$HERE/build/$NAME"
 
# ---- find the cross compiler
if [ -z "${CROSS:-}" ]; then
  for p in riscv-none-elf- riscv32-unknown-elf- riscv64-unknown-elf- riscv64-linux-gnu- riscv-none-embed-; do
    if command -v "${p}gcc" >/dev/null 2>&1; then CROSS="$p"; break; fi
  done
fi
if [ -z "${CROSS:-}" ]; then
  echo "ERROR: no RISC-V gcc found on PATH (looked for riscv-none-elf-gcc, riscv32-unknown-elf-gcc, riscv64-unknown-elf-gcc)."
  echo "       Install one (see bench/README.md) or set CROSS=<prefix>, e.g. CROSS=riscv-none-elf-"
  exit 1
fi
 
mkdir -p "$OUT"
LIBS=""
case "$ARCH" in *m*) ;; *) LIBS="-lgcc" ;; esac     # no M extension: mul/div come from libgcc
 
# ---- compile + link.  Relaxation must stay ON (the default): the linker turns "call" (auipc+jalr) into "jal".
"${CROSS}gcc" -march="$ARCH" -mabi=ilp32 $OPT -Wall -Wextra \
    -ffreestanding -nostdlib -nostartfiles -static -fno-pic -fno-pie -msmall-data-limit=0 \
    -fno-tree-loop-distribute-patterns -fno-stack-protector -fno-asynchronous-unwind-tables -fno-unwind-tables \
    -T "$HERE/link.ld" -Wl,-Map="$OUT/$NAME.map" \
    "$HERE/start.S" "$HERE/$NAME.c" $LIBS -o "$OUT/$NAME.elf"
 
# ---- the core has no AUIPC / ECALL / EBREAK / FENCE / CSR: make sure the compiler did not emit any
"${CROSS}objdump" -d "$OUT/$NAME.elf" > "$OUT/$NAME.dis"
if grep -n -E '[[:space:]](auipc|ecall|ebreak|fence|fence\.i|csr(rw|rs|rc)i?|lr\.w|sc\.w|amo[a-z]+\.w)[[:space:]]' "$OUT/$NAME.dis"; then
  echo "ERROR: the program above contains instructions this core does not implement (see $OUT/$NAME.dis)."
  echo "       (auipc usually means -mno-relax was used or the code is position independent)"
  exit 1
fi
 
# ---- binary -> one 32-bit hex word per line, as $readmemh expects (od prints little-endian words on x86 / ARM hosts)
"${CROSS}objcopy" -O binary -j .text "$OUT/$NAME.elf" "$OUT/imem.bin"
"${CROSS}objcopy" -O binary -j .rodata -j .data "$OUT/$NAME.elf" "$OUT/dmem.bin"
bin2hex() { if [ -s "$1" ]; then od -An -v -tx4 -w4 "$1" | tr -d ' ' > "$2"; else echo 00000000 > "$2"; fi; }
bin2hex "$OUT/imem.bin" "$OUT/imem.hex"
bin2hex "$OUT/dmem.bin" "$OUT/dmem.hex"
 
IW=$(wc -l < "$OUT/imem.hex" | tr -d ' ')
DW=$(wc -l < "$OUT/dmem.hex" | tr -d ' ')
[ "$IW" -le 1024 ] || { echo "ERROR: program is $IW words, instruction memory holds 1024"; exit 1; }
 
EXP=$(grep -E "^$NAME[[:space:]]" "$HERE/expected.txt" 2>/dev/null | awk '{print $2}' || true)
echo "built $NAME ($ARCH $OPT): $IW instruction words, $DW data words"
echo "  compiler : $("${CROSS}gcc" --version | head -1)"
echo "  files    : $OUT/imem.hex  $OUT/dmem.hex"
[ -n "$EXP" ] && echo "  expected : a0 = $EXP   (checksum from the same C compiled for the host)"
 
if [ -n "${DEST:-}" ]; then
  mkdir -p "$DEST"
  cp "$OUT/imem.hex" "$OUT/dmem.hex" "$DEST/"
  echo "  copied imem.hex and dmem.hex to $DEST"
fi
 


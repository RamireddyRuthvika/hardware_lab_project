#!/usr/bin/env bash
# sim.sh <benchmark> : build it, then run it on the core with iverilog and check a0 against expected.txt
#   PM=0|1|2 bash sim.sh bubble        prediction mode (default 1 = taken)
#   ARCH=rv32i bash sim.sh bubble      (passed on to build.sh)
# Needs iverilog (the Vivado route is described in README.md).
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
NAME="${1:?usage: bash sim.sh <benchmark>}"
PM="${PM:-1}"
RTL="${RTL:-$HERE/../rtl}"
TB="${TB:-$HERE/../tb_core/tb_sim.v}"
OUT="$HERE/build/$NAME"

bash "$HERE/build.sh" "$NAME"
EXP=$(grep -E "^$NAME[[:space:]]" "$HERE/expected.txt" 2>/dev/null | awk '{print $2}' || true)
EXPARG=""
[ -n "$EXP" ] && EXPARG="+EXPECT_A0X=${EXP#0x}"

iverilog -g2005 -DPM="$PM" -I"$RTL" -o "$OUT/sim" "$TB" \
    "$RTL"/id_stage.v "$RTL"/ifetch.v "$RTL"/decoder.v "$RTL"/memory.v "$RTL"/rat.v "$RTL"/regfile.v "$RTL"/rs.v \
    "$RTL"/alu.v "$RTL"/mul.v "$RTL"/div.v "$RTL"/lsq.v "$RTL"/cdb.v "$RTL"/rob.v "$RTL"/commit.v "$RTL"/core.v
# tb_sim loads imem.hex / dmem.hex from the current folder, exactly like the Vivado project does
cd "$OUT"
vvp sim ${MAXCYC:+"+MAXCYC=$MAXCYC"} $EXPARG

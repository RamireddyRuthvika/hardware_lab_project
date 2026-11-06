#!/usr/bin/env bash
# host.sh <benchmark> : compile the benchmark with the HOST gcc and print its checksum (what a0 must be).
# This is the independent reference: the same C source, run natively instead of on the core.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
NAME="${1:?usage: ./host.sh <benchmark>}"
T="$(mktemp -d)"
cat > "$T/host.c" <<'EOT'
#include <stdio.h>
int bench_main(void);
int main(void) { printf("0x%08x\n", (unsigned)bench_main()); return 0; }
EOT
gcc -O1 -w -Dmain=bench_main -c "$HERE/$NAME.c" -o "$T/b.o"
gcc -O1 -c "$T/host.c" -o "$T/h.o"
gcc "$T/b.o" "$T/h.o" -o "$T/host"
"$T/host"
rm -rf "$T"

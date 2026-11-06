// timing.c : tiny program for the top-level timing diagram (19 instructions, 35 to 39 cycles).
// Every value is read from data memory (volatile), so the compiler cannot fold anything away.
#include <stdint.h>

static volatile int d[4] = { 7, 3, 100, 5 };     // data words 0..3 (dmem.hex)

int main(void)
{
    int a = d[0];                 // lw            load
    int b = d[1];                 // lw            load
    int c = a + b;                // add           RAW on both loads: waits for the CDB
    int e = c + a;                // add           RAW on c: back-to-back (bypass)
    int m = e * b;                // mul           4-stage multiplier
    int q = d[2] / b;             // lw + div      9-cycle divider, independent of the mul
    int r = m + q;                // add           waits for BOTH the mul and the div
    d[3] = r;                     // sw            store waits for r, written to memory only at commit
    int s = d[3];                 // lw            store-to-load forwarding
    if (s > 100) d[0] = 1;        // branch        predicted by the 2-bit table; a wrong guess is repaired at commit
    else         d[1] = 2;
    return r;
}
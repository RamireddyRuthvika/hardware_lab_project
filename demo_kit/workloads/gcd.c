// gcd.c : Euclid's gcd with %  (REMU).  a0 = (gcd(A,B) << 16) | (sum of GCD_REPS further gcds of (A+r, B+r), low 16 bits).
#include <stdint.h>
#include "inputs.h"

static volatile uint32_t in_a = GCD_A, in_b = GCD_B;

static uint32_t __attribute__((noinline)) gcd(uint32_t a, uint32_t b)
{
    while (b != 0) { uint32_t t = a % b; a = b; b = t; }
    return a;
}

int main(void)
{
    uint32_t a = in_a, b = in_b, acc = 0;
    for (uint32_t r = 1; r <= GCD_REPS; r++) acc += gcd(a + r, b + r);
    return (int)((gcd(a, b) << 16) | (acc & 0xFFFFu));
}

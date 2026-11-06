// divgcd.c : Euclid's gcd on 24 x 24 number pairs (REMU in a loop) plus signed DIV / REM terms.
// Needs the M extension: this is the divider benchmark (long dependent chains of divisions).
#include <stdint.h>

static uint32_t __attribute__((noinline)) gcd(uint32_t a, uint32_t b)
{
    while (b != 0) { uint32_t t = a % b; a = b; b = t; }
    return a;
}

int main(void)
{
    uint32_t sum = 0, h = 0;
    for (uint32_t i = 1; i <= 24; i++)
        for (uint32_t j = 1; j <= 24; j++) {
            sum += gcd(i * 37u + 11u, j * 53u + 7u);
            int32_t n = (int32_t)(j * 1000u) - 12000;
            int32_t d = (int32_t)(i + 1u);
            h = (h << 3) ^ (uint32_t)(n / d) ^ (uint32_t)(n % d);
        }
    return (int)(sum ^ h);
}

// bubble.c : bubble sort of 32 words that start in .data (so dmem.hex is exercised), then a checksum.
// Branch-heavy, loads and stores. No multiply or divide (builds for rv32i and rv32im).
#include <stdint.h>
#define N 3

static uint32_t a[N] = { 18, 3, 12,};

int main(void)
{
    for (int i = 0; i < N - 1; i++)
        for (int j = 0; j < N - 1 - i; j++)
            if (a[j] > a[j + 1]) { uint32_t t = a[j]; a[j] = a[j + 1]; a[j + 1] = t; }

    uint32_t h = 0;
    for (int i = 0; i < N; i++) h = (h << 5) - h + a[i];                // h * 31 + a[i]
    for (int i = 1; i < N; i++) if (a[i - 1] > a[i]) h ^= 0xBAD0BAD0u;  // not sorted -> checksum is wrong
    return (int)h;
}

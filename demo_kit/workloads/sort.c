// sort.c : bubble sort of SORT_N numbers that start in .data (inputs.h).  a0 = (smallest << 16) | largest, XOR 0xBAD0BAD0 if not sorted.
#include <stdint.h>
#include "inputs.h"

static uint32_t a[SORT_N] = SORT_DATA;

int main(void)
{
    for (int i = 0; i < SORT_N - 1; i++)
        for (int j = 0; j < SORT_N - 1 - i; j++)
            if (a[j] > a[j + 1]) { uint32_t t = a[j]; a[j] = a[j + 1]; a[j + 1] = t; }

    uint32_t r = (a[0] << 16) | (a[SORT_N - 1] & 0xFFFFu);
    for (int i = 1; i < SORT_N; i++) if (a[i - 1] > a[i]) r ^= 0xBAD0BAD0u;     // not sorted -> a0 is visibly wrong
    return (int)r;
}

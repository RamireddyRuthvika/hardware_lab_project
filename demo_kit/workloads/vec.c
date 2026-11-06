// vec.c : a[i] += b[i] for VEC_N elements, VEC_REPS passes (vector add, independent iterations).  a0 = sum of a[] at the end.
#include <stdint.h>
#include "inputs.h"

static uint32_t a[VEC_N] = VEC_A;
static uint32_t b[VEC_N] = VEC_B;

int main(void)
{
    for (int p = 0; p < VEC_REPS; p++)
        for (int i = 0; i < VEC_N; i++) a[i] += b[i];

    uint32_t s = 0;
    for (int i = 0; i < VEC_N; i++) s += a[i];
    return (int)s;
}

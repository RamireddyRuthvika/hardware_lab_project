// matmul.c : C = A x B for MM_N x MM_N signed matrices (inputs.h).  a0 = sum of all entries of C.  Needs MUL (RV32M).
#include <stdint.h>
#include "inputs.h"

static int32_t A[MM_N * MM_N] = MM_A;
static int32_t B[MM_N * MM_N] = MM_B;

int main(void)
{
    int32_t total = 0;
    for (int i = 0; i < MM_N; i++)
        for (int j = 0; j < MM_N; j++) {
            int32_t s = 0;
            for (int k = 0; k < MM_N; k++) s += A[i * MM_N + k] * B[k * MM_N + j];
            total += s;
        }
    return (int)total;
}

// matmul.c : 8 x 8 integer matrix multiply C = A * B, then a checksum of C.
// Needs the M extension (real MUL instructions, 512 of them): this is the multiplier benchmark.
#include <stdint.h>
#define M 8

static int32_t A[M][M], B[M][M], C[M][M];

int main(void)
{
    for (int i = 0; i < M; i++)
        for (int j = 0; j < M; j++) {
            A[i][j] = (int32_t)(i * 3 + j * 5) - 20;
            B[i][j] = (int32_t)(i ^ (j * 3)) - 4;
        }

    for (int i = 0; i < M; i++)
        for (int j = 0; j < M; j++) {
            int32_t s = 0;
            for (int k = 0; k < M; k++) s += A[i][k] * B[k][j];
            C[i][j] = s;
        }

    uint32_t h = 0;
    for (int i = 0; i < M; i++)
        for (int j = 0; j < M; j++) h = (h << 5) - h + (uint32_t)C[i][j];
    return (int)h;
}

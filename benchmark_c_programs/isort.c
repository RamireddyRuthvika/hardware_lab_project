// isort.c : insertion sort of 128 pseudo-random words with a sentinel (a[0] = 0 is smaller than every key), then a checksum.
// The inner "shift while greater" loop has ONE branch per iteration and runs about 32 times per element on average,
// so almost all branches are loop back-edges that are taken.
// Result = hash of the sorted array (bit 31 = 1 if it is sorted).  No multiply or divide.
#include <stdint.h>
#define N 128
static uint32_t a[N + 1];                      // a[0] sentinel, data in a[1..N]

int main(void)
{
    uint32_t x = 0xC0FFEEu;
    a[0] = 0;
    for (uint32_t i = 1; i <= N; i++) { x ^= x << 13; x ^= x >> 17; x ^= x << 5; a[i] = (x & 0xFFFFu) + 1; }
    for (uint32_t i = 2; i <= N; i++) {
        uint32_t key = a[i];
        uint32_t j = i - 1;
        while (a[j] > key) { a[j + 1] = a[j]; j--; }
        a[j + 1] = key;
    }
    uint32_t h = 0, sorted = 1;
    for (uint32_t i = 1; i <= N; i++) { h = (h << 5) - h + a[i]; if (a[i - 1] > a[i]) sorted = 0; }
    return (int)(h ^ (sorted << 31));
}

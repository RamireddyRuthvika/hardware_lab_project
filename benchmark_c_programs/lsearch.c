// lsearch.c : linear search with a sentinel (the textbook optimisation): 128 keys looked up in an unsorted array of 128 words.
// Even keys are present (found after about 64 compares on average), odd keys are absent (the scan runs to the sentinel).
// ONE compare-and-branch per element and it is taken on every element except the last, so over 95 % of the branches are taken.
// Result = hash of the positions found.  No multiply or divide.
#include <stdint.h>
#define N 128
static uint32_t a[N + 1];

int main(void)
{
    uint32_t x = 0xABCDEu;
    for (uint32_t i = 0; i < N; i++) { x ^= x << 13; x ^= x >> 17; x ^= x << 5; a[i] = x & 0x3FFu; }
    uint32_t h = 0;
    for (uint32_t k = 0; k < N; k++) {
        uint32_t key = (k & 1) ? (0x400u + k) : a[k];
        a[N] = key;                             // sentinel: the scan always stops
        uint32_t j = 0;
        while (a[j] != key) j++;
        h = ((h << 5) - h) + j;
    }
    return (int)h;
}

// sieve.c : sieve of Eratosthenes below 1024 on a byte array (.bss): byte loads and stores, nested loops.
// Result = (number of primes << 16) | largest prime found.  No multiply or divide.
#include <stdint.h>
#define NS 1024

static uint8_t composite[NS];

int main(void)
{
    uint32_t count = 0, last = 0;
    for (uint32_t i = 2; i < NS; i++) {
        if (!composite[i]) {
            count++;
            last = i;
            for (uint32_t j = i + i; j < NS; j += i) composite[j] = 1;
        }
    }
    return (int)((count << 16) | last);
}

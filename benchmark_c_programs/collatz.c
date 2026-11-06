// collatz.c : total length of the Collatz (3n+1) sequences for n = 1..200, computed with shifts and adds only.
// A tight data-dependent loop: the even/odd branch is close to 50/50, the loop back-edge is always taken.
// Result = (sum of steps << 8) ^ (longest chain length).  No multiply or divide.
#include <stdint.h>

int main(void)
{
    uint32_t total = 0, best = 0;
    for (uint32_t n = 1; n <= 200; n++) {
        uint32_t v = n, steps = 0;
        while (v != 1) {
            if (v & 1) v = v + (v << 1) + 1;
            else       v >>= 1;
            steps++;
        }
        total += steps;
        if (steps > best) best = steps;
    }
    return (int)((total << 8) ^ best);
}

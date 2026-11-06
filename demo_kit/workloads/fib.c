// fib.c : recursive Fibonacci.  a0 = fib(FIB_N).  The argument is read from data memory (volatile) so the compiler cannot fold it away.
#include <stdint.h>
#include "inputs.h"

static volatile uint32_t n_in = FIB_N;

static uint32_t __attribute__((noinline)) fib(uint32_t n)
{
    return (n < 2) ? n : fib(n - 1) + fib(n - 2);
}

int main(void)
{
    return (int)fib(n_in);
}

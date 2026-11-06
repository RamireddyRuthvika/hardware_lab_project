// fibrec.c : recursive Fibonacci: many calls and returns (JAL / JALR), stack loads and stores.
// Result = fib(14) + (fib(10) << 16).  No multiply or divide.
#include <stdint.h>

static uint32_t __attribute__((noinline)) fib(uint32_t n)
{
    return (n < 2) ? n : fib(n - 1) + fib(n - 2);
}

int main(void)
{
    return (int)(fib(14) + (fib(10) << 16));
}

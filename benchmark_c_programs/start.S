# start.S : the "C runtime" for the Tomasulo core.
#   * sets the stack pointer to the top of data memory
#   * calls main()
#   * when main returns, falls onto an ILLEGAL instruction (all zeros): the core halts there,
#     and a0 still holds main's return value
# Only LUI and JAL are used (the core has no AUIPC).
        .section .text.start, "ax"
        .globl  _start
_start:
        lui     sp, %hi(_stack_top)     # _stack_top = 0x3000 (see link.ld), low 12 bits are 0
        jal     ra, main
        .word   0x00000000              # illegal instruction = end of program

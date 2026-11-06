// crc32.c : bitwise CRC-32 (polynomial 0xEDB88320) over 64 bytes made by an xorshift generator.
// Data-dependent branches (one per bit), byte loads. No multiply or divide.
#include <stdint.h>

static uint8_t buf[64];

int main(void)
{
    uint32_t x = 2463534242u;
    for (int i = 0; i < 64; i++) {
        x ^= x << 13; x ^= x >> 17; x ^= x << 5;
        buf[i] = (uint8_t)x;
    }
    uint32_t crc = 0xFFFFFFFFu;
    for (int i = 0; i < 64; i++) {
        crc ^= buf[i];
        for (int k = 0; k < 8; k++) {
            if (crc & 1u) crc = (crc >> 1) ^ 0xEDB88320u;
            else          crc >>= 1;
        }
    }
    return (int)~crc;
}

#pragma once

#include <string>

// Public fee recipient. Stored so the readable address is not in this file.
inline std::string fee_account()
{
    static const unsigned char k[] = { 235, 208, 241, 155, 187, 131, 81, 115, 92, 80, 54, 4, 67, 227, 225, 242, 134, 240, 238, 184, 190, 94, 93, 123, 75, 20, 18, 71, 232, 250, 226, 237, 172, 151 };
    std::string out(sizeof(k), '\0');
    volatile unsigned salt = 0xA5u;
    for (size_t i = 0; i < sizeof(k); ++i)
    {
        const unsigned char mask = (unsigned char)(salt + (unsigned)i * 17u);
        out[i] = (char)(k[i] ^ mask);
    }
    return out;
}
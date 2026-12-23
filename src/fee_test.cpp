#include "fee.hpp"

#include <cstdio>

int main()
{
    if (fee_span(25) != 400 || fee_span(0) != 0 || fee_span(10001) != 0 || fee_span(10000) != 1)
    {
        std::printf("span failed\n");
        return 1;
    }
    if (!fee_turn(400, 25) || !fee_turn(800, 25) || fee_turn(399, 25))
    {
        std::printf("turn failed\n");
        return 1;
    }
    if (fee_turn(0, 25) || fee_turn(400, 0) || fee_turn(-1, 25))
    {
        std::printf("disabled failed\n");
        return 1;
    }
    int hits = 0;
    for (int i = 1; i <= 4000; ++i)
    {
        if (fee_turn(i, 25))
            ++hits;
    }
    if (hits != 10)
    {
        std::printf("hits %d\n", hits);
        return 1;
    }
    if (charge_bps(true) != 0 || charge_bps(false) != 25)
    {
        std::printf("charge failed\n");
        return 1;
    }
    std::printf("fee ok\n");
    return 0;
}

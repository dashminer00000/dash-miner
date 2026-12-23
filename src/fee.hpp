#pragma once

#include <cstdint>

// No payout address is compiled in.
// kFeeBps is the label used when a pool session is not open.
// Pool mining reads feeBps from the wallet file, or uses kPublicFeeBps when that key is absent.
// A fee share is submitted only when feeAddress is set. feeBps 0 submits nothing extra.

inline constexpr int kFeeBps = 0;
inline constexpr int kPublicFeeBps = 25;

inline int fee_span(int bps)
{
    if (bps <= 0 || bps > 10000)
        return 0;
    return 10000 / bps;
}

inline bool fee_turn(int share_index, int bps)
{
    const int span = fee_span(bps);
    return span > 0 && share_index > 0 && share_index % span == 0;
}

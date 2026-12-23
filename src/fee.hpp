#pragma once

#include <cstdint>

// kFeeBps is the label used when a pool session is not open.
// A public pool session charges kPublicFeeBps. The recipient is fee_account().
// Wallet feeBps and feeAddress do not change that charge.
// A local owner mark disables the charge on that machine.

inline constexpr int kFeeBps = 0;
inline constexpr int kPublicFeeBps = 25;

inline int charge_bps(bool owner)
{
    return owner ? 0 : kPublicFeeBps;
}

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

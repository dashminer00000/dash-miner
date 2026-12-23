#pragma once

#include <string>

// Coins that use Ravencoin KawPow share one job shape and one epoch length.
// Pearl is a separate proof. A Pearl share is not submitted from this header.

enum class CoinKind { None, KawPow, Pearl };

struct CoinId {
    CoinKind kind = CoinKind::None;
    const char* code = "";
};

inline CoinId classify_coin(const std::string& coin)
{
    if (coin == "xna" || coin == "neurai")
        return {CoinKind::KawPow, "XNA"};
    if (coin == "rvn" || coin == "ravencoin")
        return {CoinKind::KawPow, "RVN"};
    if (coin == "quai")
        return {CoinKind::KawPow, "QUAI"};
    if (coin == "fld" || coin == "field")
        return {CoinKind::KawPow, "FLD"};
    if (coin == "prl" || coin == "pearl")
        return {CoinKind::Pearl, "PRL"};
    return {};
}

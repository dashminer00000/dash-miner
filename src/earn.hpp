#pragma once

#include <string>

// Expected earnings from network share. Fees are fractions (0.01 is 1%).
// Hash rates are hashes per second. Reward is whole coins per block.

struct EarnQuote {
    double coin_per_day = 0;
    double usd_per_day = 0;
    double power_usd_per_day = 0;
    double net_usd_per_day = 0;
    double blocks_per_day = 0;
};

double blocks_per_day(double block_sec);
double hashrate_for_one_block_per_day(double network_hs, double block_sec);
EarnQuote quote(double hashrate_hs, double network_hs, double block_sec, double reward, double price_usd,
    double pool_fee, double dev_fee, double power_w, double kwh_usd);

// Reads build/network.txt written by the local site. Live hashrate overrides the
// file rate for `coin` when it is greater than zero.
bool deck_quotes(const std::string& coin, double live_hs, std::string& pay, std::string& gap);

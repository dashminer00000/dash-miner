#include "earn.hpp"

#include <cmath>
#include <cstdio>
#include <string>
#include <vector>

double blocks_per_day(double block_sec)
{
    if (!(block_sec > 0))
        return 0;
    return 86400.0 / block_sec;
}

double hashrate_for_one_block_per_day(double network_hs, double block_sec)
{
    const double blocks = blocks_per_day(block_sec);
    if (!(network_hs > 0) || !(blocks > 0))
        return 0;
    return network_hs / blocks;
}

EarnQuote quote(double hashrate_hs, double network_hs, double block_sec, double reward, double price_usd,
    double pool_fee, double dev_fee, double power_w, double kwh_usd)
{
    EarnQuote out;
    if (!(hashrate_hs > 0) || !(network_hs > 0) || !(block_sec > 0) || !(reward > 0))
        return out;
    if (pool_fee < 0 || pool_fee >= 1 || dev_fee < 0 || dev_fee >= 1)
        return out;
    out.blocks_per_day = (hashrate_hs / network_hs) * blocks_per_day(block_sec);
    out.coin_per_day = out.blocks_per_day * reward * (1.0 - pool_fee) * (1.0 - dev_fee);
    if (price_usd > 0)
        out.usd_per_day = out.coin_per_day * price_usd;
    if (power_w > 0 && kwh_usd > 0)
        out.power_usd_per_day = (power_w / 1000.0) * 24.0 * kwh_usd;
    out.net_usd_per_day = out.usd_per_day - out.power_usd_per_day;
    return out;
}

namespace {

struct Row {
    std::string coin;
    double network_hs = 0;
    double block_sec = 0;
    double reward = 0;
    double price_usd = 0;
    double pool_fee = 0;
    double dev_fee = 0;
    double hash_hs = 0;
    double power_w = 0;
    double kwh_usd = 0;
};

bool load_rows(std::vector<Row>& rows)
{
    FILE* file = std::fopen("build\\network.txt", "rb");
    if (!file)
        return false;
    char line[512];
    while (std::fgets(line, sizeof(line), file))
    {
        Row row;
        char coin[16]{};
        if (std::sscanf(line, "%15s %lf %lf %lf %lf %lf %lf %lf %lf %lf", coin, &row.network_hs, &row.block_sec,
                &row.reward, &row.price_usd, &row.pool_fee, &row.dev_fee, &row.hash_hs, &row.power_w,
                &row.kwh_usd) != 10)
            continue;
        row.coin = coin;
        rows.push_back(row);
    }
    std::fclose(file);
    return !rows.empty();
}

std::string money(double usd)
{
    char buf[64];
    std::snprintf(buf, sizeof(buf), "%.2f USD/day", usd);
    return buf;
}

std::string ph(double hs)
{
    char buf[64];
    std::snprintf(buf, sizeof(buf), "%.1f PH/s", hs / 1e15);
    return buf;
}

} // namespace

bool deck_quotes(const std::string& coin, double live_hs, std::string& pay, std::string& gap)
{
    std::vector<Row> rows;
    if (!load_rows(rows))
        return false;
    const Row* active = nullptr;
    const Row* pearl = nullptr;
    for (const Row& row : rows)
    {
        if (row.coin == coin)
            active = &row;
        if (row.coin == "PRL")
            pearl = &row;
    }
    if (!active)
        active = &rows[0];
    const double rate = live_hs > 0 && active->coin == coin ? live_hs : active->hash_hs;
    const EarnQuote got = quote(rate, active->network_hs, active->block_sec, active->reward, active->price_usd,
        active->pool_fee, active->dev_fee, active->power_w, active->kwh_usd);
    pay = money(got.usd_per_day) + " gross, " + money(got.net_usd_per_day) + " net";
    if (!pearl)
    {
        gap = "waiting";
        return true;
    }
    const double need = hashrate_for_one_block_per_day(pearl->network_hs, pearl->block_sec);
    const double have = pearl->hash_hs > 0 ? pearl->hash_hs : 0;
    const double short_hs = need > have ? need - have : 0;
    gap = ph(short_hs) + " short of 1 block/day";
    return true;
}

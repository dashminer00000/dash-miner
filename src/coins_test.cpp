#include "coins.hpp"

#include <cstdio>
#include <string>

static int fail(const char* text)
{
    std::printf("%s\n", text);
    return 1;
}

int main()
{
    const CoinId xna = classify_coin("neurai");
    const CoinId rvn = classify_coin("ravencoin");
    const CoinId quai = classify_coin("quai");
    const CoinId fld = classify_coin("field");
    const CoinId pearl = classify_coin("pearl");
    const CoinId eth = classify_coin("eth");
    if (xna.kind != CoinKind::KawPow || std::string(xna.code) != "XNA")
        return fail("xna");
    if (rvn.kind != CoinKind::KawPow || std::string(rvn.code) != "RVN")
        return fail("rvn");
    if (quai.kind != CoinKind::KawPow || std::string(quai.code) != "QUAI")
        return fail("quai");
    if (fld.kind != CoinKind::KawPow || std::string(fld.code) != "FLD")
        return fail("fld");
    if (pearl.kind != CoinKind::Pearl || std::string(pearl.code) != "PRL")
        return fail("pearl");
    if (eth.kind != CoinKind::None)
        return fail("eth");
    std::printf("coins ok\n");
    return 0;
}

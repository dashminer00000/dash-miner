#include "program.hpp"

#include <array>
#include <ostream>
#include <string>
#include <utility>

static_assert(sizeof(CacheOp) == 12, "CacheOp layout");
static_assert(sizeof(MathOp) == 20, "MathOp layout");
static_assert(sizeof(DagOp) == 8, "DagOp layout");
static_assert(sizeof(RoundOps) == 524, "RoundOps layout");

namespace
{
constexpr uint32_t kFnvBasis = 0x811c9dc5u;
constexpr uint32_t kFnvPrime = 0x01000193u;

uint32_t fnv1a(uint32_t u, uint32_t v)
{
    return (u ^ v) * kFnvPrime;
}

struct Kiss
{
    uint32_t z;
    uint32_t w;
    uint32_t jsr;
    uint32_t jcong;

    uint32_t next()
    {
        z = 36969u * (z & 0xffffu) + (z >> 16);
        w = 18000u * (w & 0xffffu) + (w >> 16);
        jcong = 69069u * jcong + 1234567u;
        jsr ^= (jsr << 17);
        jsr ^= (jsr >> 13);
        jsr ^= (jsr << 5);
        return (((z << 16) + w) ^ jcong) + jsr;
    }
};

void emit_merge(std::ostream& os, const std::string& dst, const std::string& src, uint32_t sel)
{
    const uint32_t shift = (sel >> 16) % 31u + 1u;
    switch (sel % 4u)
    {
    case 0:
        os << dst << " = (" << dst << " * 33u) + " << src << ";";
        break;
    case 1:
        os << dst << " = (" << dst << " ^ " << src << ") * 33u;";
        break;
    case 2:
        os << dst << " = drotl_c(" << dst << ", " << shift << ") ^ " << src << ";";
        break;
    default:
        os << dst << " = drotr_c(" << dst << ", " << shift << ") ^ " << src << ";";
        break;
    }
}

const char* math_expr(uint32_t sel)
{
    switch (sel % 11u)
    {
    case 0:
        return "sa + sb";
    case 1:
        return "sa * sb";
    case 2:
        return "__umulhi(sa, sb)";
    case 3:
        return "(sa < sb ? sa : sb)";
    case 4:
        return "drotl32(sa, sb)";
    case 5:
        return "drotr32(sa, sb)";
    case 6:
        return "(sa & sb)";
    case 7:
        return "(sa | sb)";
    case 8:
        return "(sa ^ sb)";
    case 9:
        return "((uint32_t)__clz(sa) + (uint32_t)__clz(sb))";
    default:
        return "((uint32_t)__popc(sa) + (uint32_t)__popc(sb))";
    }
}
} // namespace

void build_kawpow_program(uint64_t block_number, RoundOps out[64])
{
    const uint64_t period = block_number / 3u;
    const uint32_t seed_lo = static_cast<uint32_t>(period);
    const uint32_t seed_hi = static_cast<uint32_t>(period >> 32);

    const uint32_t z = fnv1a(kFnvBasis, seed_lo);
    const uint32_t w = fnv1a(z, seed_hi);
    const uint32_t jsr = fnv1a(w, seed_lo);
    const uint32_t jcong = fnv1a(jsr, seed_hi);
    Kiss rng{z, w, jsr, jcong};

    std::array<uint32_t, 32> dst_seq{};
    std::array<uint32_t, 32> src_seq{};
    for (uint32_t i = 0; i < 32; ++i)
    {
        dst_seq[i] = i;
        src_seq[i] = i;
    }
    for (uint32_t i = 32; i > 1; --i)
    {
        std::swap(dst_seq[i - 1], dst_seq[rng.next() % i]);
        std::swap(src_seq[i - 1], src_seq[rng.next() % i]);
    }

    uint32_t dst_counter = 0;
    uint32_t src_counter = 0;
    auto next_dst = [&]() { return dst_seq[(dst_counter++) % 32]; };
    auto next_src = [&]() { return src_seq[(src_counter++) % 32]; };

    // cpp-kawpow passes the RNG into each round by value, so every round
    // replays the same program. Only the round index changes the DAG lane.
    const Kiss saved = rng;
    for (int r = 0; r < 64; ++r)
    {
        rng = saved;
        dst_counter = 0;
        src_counter = 0;
        RoundOps& round = out[r];
        for (int i = 0; i < 18; ++i)
        {
            if (i < 11)
            {
                round.cache[i].src = next_src();
                round.cache[i].dst = next_dst();
                round.cache[i].sel = rng.next();
            }
            const uint32_t src_rnd = rng.next() % (32u * 31u);
            uint32_t src1 = src_rnd % 32u;
            uint32_t src2 = src_rnd / 32u;
            if (src2 >= src1)
                ++src2;
            round.math[i].src1 = src1;
            round.math[i].src2 = src2;
            round.math[i].sel1 = rng.next();
            round.math[i].dst = next_dst();
            round.math[i].sel2 = rng.next();
        }
        for (int i = 0; i < 4; ++i)
        {
            round.dag[i].dst = i == 0 ? 0u : next_dst();
            round.dag[i].sel = rng.next();
        }
    }
}

void emit_search_rounds(std::ostream& os, const RoundOps rounds[64], uint64_t block_number)
{
    os << "#pragma once\n";
    os << "// Generated Dash Miner period program. Do not edit.\n";
    os << "// Block " << block_number << ", period " << (block_number / 3u) << ".\n\n";
    os << "constexpr int kPeriodBlock = " << block_number << ";\n\n";
    os << "__device__ __forceinline__ void dash_rounds(\n";
    for (int i = 0; i < 32; ++i)
        os << "    uint32_t& m" << i << ",\n";
    os << "    const uint32_t* __restrict__ dag,\n";
    os << "    uint32_t num_items,\n";
    os << "    const uint32_t* __restrict__ s_l1)\n{\n";
    os << "    const int lane = (int)(threadIdx.x & 15);\n";
    os << "    const uint64_t dag_magic = (~0ull / (uint64_t)num_items) + 1ull;\n";
    os << "#pragma unroll 1\n";
    os << "    for (int round_i = 0; round_i < 64; ++round_i)\n";
    os << "    {\n";

    for (int r = 0; r < 64; ++r)
    {
        const int lane_pick = r & 15;
        const RoundOps& round = rounds[r];
        os << "        if (round_i == " << r << ")\n";
        os << "        {\n";
        os << "            const uint32_t pick = __shfl_sync(0xffffffffu, m0, " << lane_pick << ", 16);\n";
        os << "            const uint32_t item = dash_mod(pick, num_items, dag_magic);\n";
        os << "            const uint32_t* row = dag + ((uint64_t)item << 6) + ((uint32_t)lane << 2);\n";
        os << "            const uint4 got = ldcs_u4(row);\n";

        for (int i = 0; i < 18; ++i)
        {
            if (i < 11)
            {
                const CacheOp& op = round.cache[i];
                os << "            { uint32_t cdata = s_l1[m" << op.src << " & 4095u]; ";
                emit_merge(os, "m" + std::to_string(op.dst), "cdata", op.sel);
                os << " }\n";
            }
            const MathOp& op = round.math[i];
            os << "            { uint32_t sa = m" << op.src1 << "; uint32_t sb = m" << op.src2
               << "; uint32_t data = " << math_expr(op.sel1) << "; ";
            emit_merge(os, "m" + std::to_string(op.dst), "data", op.sel2);
            os << " }\n";
        }
        os << "            const int src = (lane ^ " << lane_pick << ") & 15;\n";
        os << "            uint32_t w0 = __shfl_sync(0xffffffffu, got.x, src, 16);\n";
        os << "            uint32_t w1 = __shfl_sync(0xffffffffu, got.y, src, 16);\n";
        os << "            uint32_t w2 = __shfl_sync(0xffffffffu, got.z, src, 16);\n";
        os << "            uint32_t w3 = __shfl_sync(0xffffffffu, got.w, src, 16);\n";
        const char* words[4] = {"w0", "w1", "w2", "w3"};
        for (int i = 0; i < 4; ++i)
        {
            os << "            { ";
            emit_merge(os, "m" + std::to_string(round.dag[i].dst), words[i], round.dag[i].sel);
            os << " }\n";
        }
        os << "        }\n";
    }
    os << "    }\n";
    os << "}\n";
}

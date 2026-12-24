// Dash Miner — KawPow.
// The default period program is generated and unrolled. Other periods use the same
// RoundOps record through a separate interpreter. Keccak is the Apache-2.0 ethash permutation.

#define WIN32_LEAN_AND_MEAN
#define NOMINMAX

#include <cuda_runtime.h>
#include <stdint.h>

#include "keccak_dev.cuh"
#include "ops.hpp"

// The interpreter reads this. The unrolled kernel does not.
__constant__ RoundOps g_rounds[64];
__constant__ uint32_t g_target[8];

struct DashHit {
    unsigned found;
    unsigned pad;
    unsigned long long nonce;
    unsigned mix[8];
    unsigned final_hash[8];
};

__device__ __forceinline__ uint32_t dash_fnv1(uint32_t u, uint32_t v)
{
    return (u * 0x01000193u) ^ v;
}

__device__ __forceinline__ uint32_t dash_fnv1a(uint32_t u, uint32_t v)
{
    return (u ^ v) * 0x01000193u;
}

__device__ __forceinline__ uint32_t dash_kiss(uint32_t& z, uint32_t& w, uint32_t& jsr, uint32_t& jcong)
{
    z = 36969u * (z & 0xffffu) + (z >> 16);
    w = 18000u * (w & 0xffffu) + (w >> 16);
    jcong = 69069u * jcong + 1234567u;
    jsr ^= (jsr << 17);
    jsr ^= (jsr >> 13);
    jsr ^= (jsr << 5);
    return (((z << 16) + w) ^ jcong) + jsr;
}

__device__ __forceinline__ uint32_t drotl32(uint32_t n, uint32_t c)
{
    c &= 31u;
    const uint32_t neg = (uint32_t)(-(int)c);
    return (n << c) | (n >> (neg & 31u));
}

__device__ __forceinline__ uint32_t drotr32(uint32_t n, uint32_t c)
{
    c &= 31u;
    const uint32_t neg = (uint32_t)(-(int)c);
    return (n >> c) | (n << (neg & 31u));
}

__device__ __forceinline__ uint32_t drotl_c(uint32_t n, int c)
{
    return (n << c) | (n >> (32 - c));
}

__device__ __forceinline__ uint32_t drotr_c(uint32_t n, int c)
{
    return (n >> c) | (n << (32 - c));
}

__device__ __forceinline__ uint4 ldcs_u4(const uint32_t* p)
{
    uint4 v;
    asm volatile("ld.global.cs.v4.u32 {%0, %1, %2, %3}, [%4];"
                 : "=r"(v.x), "=r"(v.y), "=r"(v.z), "=r"(v.w)
                 : "l"(p));
    return v;
}

__device__ __forceinline__ uint32_t dash_mod(uint32_t n, uint32_t d, uint64_t magic)
{
    uint64_t hi;
    asm volatile("mul.hi.u64 %0, %1, %2;" : "=l"(hi) : "l"((uint64_t)n), "l"(magic));
    return n - (uint32_t)hi * d;
}

#include "search_rounds.cuh"

__device__ void load16(const uint32_t* p, uint32_t o[16])
{
    const uint4 a = __ldg(reinterpret_cast<const uint4*>(p));
    const uint4 b = __ldg(reinterpret_cast<const uint4*>(p + 4));
    const uint4 c = __ldg(reinterpret_cast<const uint4*>(p + 8));
    const uint4 d = __ldg(reinterpret_cast<const uint4*>(p + 12));
    o[0] = a.x;
    o[1] = a.y;
    o[2] = a.z;
    o[3] = a.w;
    o[4] = b.x;
    o[5] = b.y;
    o[6] = b.z;
    o[7] = b.w;
    o[8] = c.x;
    o[9] = c.y;
    o[10] = c.z;
    o[11] = c.w;
    o[12] = d.x;
    o[13] = d.y;
    o[14] = d.z;
    o[15] = d.w;
}

__device__ void store16(uint32_t* p, const uint32_t o[16])
{
    const uint4 a = make_uint4(o[0], o[1], o[2], o[3]);
    const uint4 b = make_uint4(o[4], o[5], o[6], o[7]);
    const uint4 c = make_uint4(o[8], o[9], o[10], o[11]);
    const uint4 d = make_uint4(o[12], o[13], o[14], o[15]);
    *reinterpret_cast<uint4*>(p) = a;
    *reinterpret_cast<uint4*>(p + 4) = b;
    *reinterpret_cast<uint4*>(p + 8) = c;
    *reinterpret_cast<uint4*>(p + 12) = d;
}

__global__ void fill_dag_kernel(uint32_t* __restrict__ dag, const uint32_t* __restrict__ cache,
    uint32_t num_cache, uint32_t start, uint32_t count)
{
    const uint32_t index = start + blockIdx.x * blockDim.x + threadIdx.x;
    if (index >= start + count)
        return;

    uint32_t mix[16];
    load16(cache + (uint64_t)(index % num_cache) * 16u, mix);
    mix[0] ^= index;
    dash_keccak512_inplace(mix);

    for (uint32_t j = 0; j < 512; ++j)
    {
        const uint32_t parent = dash_fnv1(index ^ j, mix[j & 15u]) % num_cache;
        uint32_t item[16];
        load16(cache + (uint64_t)parent * 16u, item);
#pragma unroll
        for (int k = 0; k < 16; ++k)
            mix[k] = dash_fnv1(mix[k], item[k]);
    }

    dash_keccak512_inplace(mix);
    store16(dag + (uint64_t)index * 16u, mix);
}

__device__ __noinline__ void kawpow_seed(const uint32_t header[8], uint64_t nonce, uint32_t carry[8])
{
    const uint32_t raven[15] = {0x00000072u, 0x00000041u, 0x00000056u, 0x00000045u, 0x0000004Eu,
        0x00000043u, 0x0000004Fu, 0x00000049u, 0x0000004Eu, 0x0000004Bu, 0x00000041u, 0x00000057u,
        0x00000050u, 0x0000004Fu, 0x00000057u};
    uint32_t st[25];
#pragma unroll
    for (int i = 0; i < 25; ++i)
        st[i] = 0;
#pragma unroll
    for (int i = 0; i < 8; ++i)
        st[i] = header[i];
    st[8] = (uint32_t)nonce;
    st[9] = (uint32_t)(nonce >> 32);
#pragma unroll
    for (int i = 0; i < 15; ++i)
        st[10 + i] = raven[i];
    dash_keccakf800(st);
#pragma unroll
    for (int i = 0; i < 8; ++i)
        carry[i] = st[i];
}

__device__ __noinline__ void kawpow_final(const uint32_t carry[8], const uint32_t mix[8], uint32_t out[8])
{
    const uint32_t raven[15] = {0x00000072u, 0x00000041u, 0x00000056u, 0x00000045u, 0x0000004Eu,
        0x00000043u, 0x0000004Fu, 0x00000049u, 0x0000004Eu, 0x0000004Bu, 0x00000041u, 0x00000057u,
        0x00000050u, 0x0000004Fu, 0x00000057u};
    uint32_t st[25];
#pragma unroll
    for (int i = 0; i < 25; ++i)
        st[i] = 0;
#pragma unroll
    for (int i = 0; i < 8; ++i)
        st[i] = carry[i];
#pragma unroll
    for (int i = 0; i < 8; ++i)
        st[8 + i] = mix[i];
#pragma unroll
    for (int i = 0; i < 9; ++i)
        st[16 + i] = raven[i];
    dash_keccakf800(st);
#pragma unroll
    for (int i = 0; i < 8; ++i)
        out[i] = st[i];
}

struct DashHeader
{
    uint32_t w[8];
};

__device__ __forceinline__ void dash_hash(const uint32_t* __restrict__ dag, uint32_t num_items,
    const uint32_t* s_l1, DashHeader hdr, uint64_t nonce, uint32_t* final_out, uint32_t* mix_out,
    uint32_t* acc)
{
    const int lane = (int)(threadIdx.x & 15);
    const int group = (int)(threadIdx.x >> 4);

    uint32_t carry[8] = {};
    if (lane == 0)
        kawpow_seed(hdr.w, nonce, carry);
#pragma unroll
    for (int i = 0; i < 8; ++i)
    {
        const uint32_t v = carry[i];
        carry[i] = __shfl_sync(0xffffffffu, v, 0, 16);
    }

    uint32_t z = dash_fnv1a(0x811c9dc5u, carry[0]);
    uint32_t w = dash_fnv1a(z, carry[1]);
    uint32_t jsr = dash_fnv1a(w, (uint32_t)lane);
    uint32_t jcong = dash_fnv1a(jsr, (uint32_t)lane);

#define K(n) uint32_t m##n = dash_kiss(z, w, jsr, jcong);
    K(0) K(1) K(2) K(3) K(4) K(5) K(6) K(7) K(8) K(9) K(10) K(11) K(12) K(13) K(14) K(15)
    K(16) K(17) K(18) K(19) K(20) K(21) K(22) K(23) K(24) K(25) K(26) K(27) K(28) K(29) K(30) K(31)
#undef K

    dash_rounds(m0, m1, m2, m3, m4, m5, m6, m7, m8, m9, m10, m11, m12, m13, m14, m15, m16, m17, m18,
        m19, m20, m21, m22, m23, m24, m25, m26, m27, m28, m29, m30, m31, dag, num_items, s_l1);

    uint32_t lh = 0x811c9dc5u;
#define A(n) lh = dash_fnv1a(lh, m##n);
    A(0) A(1) A(2) A(3) A(4) A(5) A(6) A(7) A(8) A(9) A(10) A(11) A(12) A(13) A(14) A(15)
    A(16) A(17) A(18) A(19) A(20) A(21) A(22) A(23) A(24) A(25) A(26) A(27) A(28) A(29) A(30) A(31)
#undef A

    uint32_t mh[8];
#pragma unroll
    for (int word = 0; word < 8; ++word)
    {
        const uint32_t a = __shfl_sync(0xffffffffu, lh, word, 16);
        const uint32_t b = __shfl_sync(0xffffffffu, lh, word + 8, 16);
        mh[word] = dash_fnv1a(dash_fnv1a(0x811c9dc5u, a), b);
    }

    if (lane == 0)
    {
        uint32_t fin[8];
        kawpow_final(carry, mh, fin);
        if (group == 0)
        {
            if (final_out)
            {
#pragma unroll
                for (int i = 0; i < 8; ++i)
                    final_out[i] = fin[i];
            }
            if (mix_out)
            {
#pragma unroll
                for (int i = 0; i < 8; ++i)
                    mix_out[i] = mh[i];
            }
        }
        if (acc)
            *acc ^= fin[0];
    }
}

__global__ void __launch_bounds__(256, 2) burn_kernel(const uint32_t* dag, uint32_t num_items,
    DashHeader hdr, uint64_t nonce_base, uint32_t iters, uint32_t* sink, uint32_t* final_out,
    uint32_t* mix_out)
{
    __shared__ uint32_t s_l1[4096];
    for (int i = threadIdx.x; i < 4096; i += blockDim.x)
        s_l1[i] = dag[i];
    __syncthreads();

    const int lane = (int)(threadIdx.x & 15);
    const int slot = (int)(threadIdx.x >> 4);
    const int slots = (int)(blockDim.x >> 4);
    const uint64_t stride = (uint64_t)gridDim.x * (uint64_t)slots;
    uint64_t n = (uint64_t)blockIdx.x * (uint64_t)slots + (uint64_t)slot;
    uint32_t acc = 0;
#pragma unroll 1
    for (uint32_t it = 0; it < iters; ++it, n += stride)
        dash_hash(dag, num_items, s_l1, hdr, nonce_base + n, final_out, mix_out, lane == 0 ? &acc : nullptr);
    if (lane == 0 && sink)
        sink[(uint64_t)blockIdx.x * (uint64_t)slots + (uint64_t)slot] = acc;
}

// Merge and math match program.cpp emit_merge and math_expr. Kept out of burn_kernel
// so the unrolled period is not compiled into this path.
__device__ __forceinline__ uint32_t dash_merge(uint32_t dst, uint32_t src, uint32_t sel)
{
    const uint32_t shift = ((sel >> 16) % 31u) + 1u;
    switch (sel % 4u)
    {
    case 0:
        return (dst * 33u) + src;
    case 1:
        return (dst ^ src) * 33u;
    case 2:
        return drotl_c(dst, (int)shift) ^ src;
    default:
        return drotr_c(dst, (int)shift) ^ src;
    }
}

__device__ __forceinline__ uint32_t dash_math(uint32_t sa, uint32_t sb, uint32_t sel)
{
    switch (sel % 11u)
    {
    case 0:
        return sa + sb;
    case 1:
        return sa * sb;
    case 2:
        return __umulhi(sa, sb);
    case 3:
        return sa < sb ? sa : sb;
    case 4:
        return drotl32(sa, sb);
    case 5:
        return drotr32(sa, sb);
    case 6:
        return sa & sb;
    case 7:
        return sa | sb;
    case 8:
        return sa ^ sb;
    case 9:
        return (uint32_t)__clz(sa) + (uint32_t)__clz(sb);
    default:
        return (uint32_t)__popc(sa) + (uint32_t)__popc(sb);
    }
}

__device__ __noinline__ void dash_rounds_interp(uint32_t m[32], const uint32_t* __restrict__ dag,
    uint32_t num_items, const uint32_t* __restrict__ s_l1)
{
    const int lane = (int)(threadIdx.x & 15);
    const uint64_t dag_magic = (~0ull / (uint64_t)num_items) + 1ull;
    for (int r = 0; r < 64; ++r)
    {
        const int lane_pick = r & 15;
        const uint32_t pick = __shfl_sync(0xffffffffu, m[0], lane_pick, 16);
        const uint32_t item = dash_mod(pick, num_items, dag_magic);
        const uint32_t* row = dag + ((uint64_t)item << 6) + ((uint32_t)lane << 2);
        const uint4 got = ldcs_u4(row);
        const int src = (lane ^ lane_pick) & 15;
        const uint32_t w0 = __shfl_sync(0xffffffffu, got.x, src, 16);
        const uint32_t w1 = __shfl_sync(0xffffffffu, got.y, src, 16);
        const uint32_t w2 = __shfl_sync(0xffffffffu, got.z, src, 16);
        const uint32_t w3 = __shfl_sync(0xffffffffu, got.w, src, 16);
        const uint32_t words[4] = {w0, w1, w2, w3};

        for (int i = 0; i < 18; ++i)
        {
            if (i < 11)
            {
                const uint32_t csrc = g_rounds[r].cache[i].src & 31u;
                const uint32_t cdst = g_rounds[r].cache[i].dst & 31u;
                const uint32_t cdata = s_l1[m[csrc] & 4095u];
                m[cdst] = dash_merge(m[cdst], cdata, g_rounds[r].cache[i].sel);
            }
            const uint32_t s1 = g_rounds[r].math[i].src1 & 31u;
            const uint32_t s2 = g_rounds[r].math[i].src2 & 31u;
            const uint32_t mdst = g_rounds[r].math[i].dst & 31u;
            const uint32_t data = dash_math(m[s1], m[s2], g_rounds[r].math[i].sel1);
            m[mdst] = dash_merge(m[mdst], data, g_rounds[r].math[i].sel2);
        }
        for (int i = 0; i < 4; ++i)
        {
            const uint32_t ddst = g_rounds[r].dag[i].dst & 31u;
            m[ddst] = dash_merge(m[ddst], words[i], g_rounds[r].dag[i].sel);
        }
    }
}

__device__ __forceinline__ unsigned long long dash_bswap64(unsigned long long x)
{
    x = ((x & 0x00ff00ff00ff00ffull) << 8) | ((x & 0xff00ff00ff00ff00ull) >> 8);
    x = ((x & 0x0000ffff0000ffffull) << 16) | ((x & 0xffff0000ffff0000ull) >> 16);
    x = (x << 32) | (x >> 32);
    return x;
}

__device__ __forceinline__ int dash_share(const uint32_t fin[8])
{
    for (int i = 0; i < 4; ++i)
    {
        const unsigned long long a = dash_bswap64(
            (unsigned long long)fin[i * 2] | ((unsigned long long)fin[i * 2 + 1] << 32));
        const unsigned long long b = dash_bswap64(
            (unsigned long long)g_target[i * 2] | ((unsigned long long)g_target[i * 2 + 1] << 32));
        if (a < b)
            return 1;
        if (a > b)
            return 0;
    }
    return 1;
}

__device__ void dash_hash_interp(const uint32_t* __restrict__ dag, uint32_t num_items,
    const uint32_t* s_l1, DashHeader hdr, uint64_t nonce, uint32_t* final_out, uint32_t* mix_out,
    uint32_t* acc, DashHit* hit)
{
    const int lane = (int)(threadIdx.x & 15);
    const int group = (int)(threadIdx.x >> 4);

    uint32_t carry[8] = {};
    if (lane == 0)
        kawpow_seed(hdr.w, nonce, carry);
#pragma unroll
    for (int i = 0; i < 8; ++i)
    {
        const uint32_t v = carry[i];
        carry[i] = __shfl_sync(0xffffffffu, v, 0, 16);
    }

    uint32_t z = dash_fnv1a(0x811c9dc5u, carry[0]);
    uint32_t w = dash_fnv1a(z, carry[1]);
    uint32_t jsr = dash_fnv1a(w, (uint32_t)lane);
    uint32_t jcong = dash_fnv1a(jsr, (uint32_t)lane);

    uint32_t m[32];
#pragma unroll 1
    for (int i = 0; i < 32; ++i)
        m[i] = dash_kiss(z, w, jsr, jcong);

    dash_rounds_interp(m, dag, num_items, s_l1);

    uint32_t lh = 0x811c9dc5u;
#pragma unroll 1
    for (int i = 0; i < 32; ++i)
        lh = dash_fnv1a(lh, m[i]);

    uint32_t mh[8];
#pragma unroll
    for (int word = 0; word < 8; ++word)
    {
        const uint32_t a = __shfl_sync(0xffffffffu, lh, word, 16);
        const uint32_t b = __shfl_sync(0xffffffffu, lh, word + 8, 16);
        mh[word] = dash_fnv1a(dash_fnv1a(0x811c9dc5u, a), b);
    }

    if (lane == 0)
    {
        uint32_t fin[8];
        kawpow_final(carry, mh, fin);
        if (group == 0)
        {
            if (final_out)
            {
#pragma unroll
                for (int i = 0; i < 8; ++i)
                    final_out[i] = fin[i];
            }
            if (mix_out)
            {
#pragma unroll
                for (int i = 0; i < 8; ++i)
                    mix_out[i] = mh[i];
            }
        }
        if (hit && dash_share(fin))
        {
            if (atomicCAS(&hit->found, 0u, 1u) == 0u)
            {
                hit->nonce = nonce;
#pragma unroll
                for (int i = 0; i < 8; ++i)
                {
                    hit->mix[i] = mh[i];
                    hit->final_hash[i] = fin[i];
                }
            }
        }
        if (acc)
            *acc ^= fin[0];
    }
}

__global__ void __launch_bounds__(256, 1) burn_kernel_interp(const uint32_t* dag, uint32_t num_items,
    DashHeader hdr, uint64_t nonce_base, uint32_t iters, uint32_t* sink, uint32_t* final_out,
    uint32_t* mix_out, DashHit* hit)
{
    __shared__ uint32_t s_l1[4096];
    for (int i = threadIdx.x; i < 4096; i += blockDim.x)
        s_l1[i] = dag[i];
    __syncthreads();

    const int lane = (int)(threadIdx.x & 15);
    const int slot = (int)(threadIdx.x >> 4);
    const int slots = (int)(blockDim.x >> 4);
    const uint64_t stride = (uint64_t)gridDim.x * (uint64_t)slots;
    uint64_t n = (uint64_t)blockIdx.x * (uint64_t)slots + (uint64_t)slot;
    uint32_t acc = 0;
#pragma unroll 1
    for (uint32_t it = 0; it < iters; ++it, n += stride)
        dash_hash_interp(dag, num_items, s_l1, hdr, nonce_base + n, final_out, mix_out,
            lane == 0 ? &acc : nullptr, hit);
    if (lane == 0 && sink)
        sink[(uint64_t)blockIdx.x * (uint64_t)slots + (uint64_t)slot] = acc;
}

#include "deck.hpp"
#include "earn.hpp"
#include "fee.hpp"
#include "coins.hpp"
#include "pearl_gate.hpp"
#include "program.hpp"
#include "stratum.hpp"
#include "period_jit.hpp"
#include "gpu_archs.h"

#include <ethash/progpow.hpp>
#include "ethash-internal.hpp"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <memory>
#include <condition_variable>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <string>
#include <thread>

namespace
{
void stage(const char* msg)
{
    if (FILE* mark = std::fopen("build\\status.txt", "w"))
    {
        std::fputs(msg, mark);
        std::fputc('\n', mark);
        std::fflush(mark);
        std::fclose(mark);
    }
}

[[noreturn]] void hold(const char* what, const std::string& detail)
{
    stage(what);
    deck::hide_cursor();
    for (;;)
    {
        deck::home();
        deck::banner();
        deck::rule();
        deck::line("worker", "dash");
        deck::fail(what, detail.c_str());
        deck::note("window held");
        std::fputs("\x1b[J", stdout);
        std::fflush(stdout);
        Sleep(1000);
    }
}

std::string hex_words(const uint32_t* w, int n)
{
    std::string s;
    s.resize((size_t)n * 8);
    static const char* digits = "0123456789abcdef";
    for (int i = 0; i < n; ++i)
    {
        uint32_t v = w[i];
        for (int b = 0; b < 4; ++b)
        {
            const uint8_t byte = (uint8_t)(v >> (8 * b));
            s[(size_t)i * 8 + (size_t)b * 2] = digits[byte >> 4];
            s[(size_t)i * 8 + (size_t)b * 2 + 1] = digits[byte & 15];
        }
    }
    return s;
}

std::string one_dec(double v)
{
    char buf[64];
    std::snprintf(buf, sizeof(buf), "%.2f MH/s", v);
    return buf;
}

std::string lower_token(const char* text)
{
    std::string out;
    if (!text)
        return out;
    for (const unsigned char* p = reinterpret_cast<const unsigned char*>(text); *p; ++p)
    {
        unsigned char c = *p;
        if (c >= 'A' && c <= 'Z')
            c = static_cast<unsigned char>(c - 'A' + 'a');
        if (!((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')))
            return std::string();
        out.push_back(static_cast<char>(c));
        if (out.size() > 24)
            return std::string();
    }
    return out;
}

bool parse_u64(const char* text, uint64_t& out)
{
    if (!text || !text[0])
        return false;
    uint64_t value = 0;
    for (const char* p = text; *p; ++p)
    {
        if (*p < '0' || *p > '9')
            return false;
        const uint64_t digit = static_cast<uint64_t>(*p - '0');
        if (value > (UINT64_MAX - digit) / 10u)
            return false;
        value = value * 10u + digit;
    }
    out = value;
    return true;
}

bool other_algorithm(const std::string& coin)
{
    static const char* names[] = {"eth", "etc", "erg", "ergo", "btc", "kas", "kda", "rxd", "alph", "flux", "zel",
        "nex", "qtc", "epic", "dcr", "xel", "qbit", "qubit", "ctxc", "cfx", "iron", "xmr", "zec"};
    for (const char* name : names)
    {
        if (coin == name)
            return true;
    }
    return false;
}

struct Job
{
    std::string coin = "XNA";
    int block = kPeriodBlock;
    bool fast = true;
    bool pool = false;
    std::string error_what;
    std::string error_detail;
};

Job parse_job(int argc, char** argv)
{
    Job job;
    std::string coin = "xna";
    if (argc >= 2 && argv[1] && argv[1][0])
    {
        coin = lower_token(argv[1]);
        if (coin.empty())
        {
            job.error_what = "error coin";
            job.error_detail = "unknown coin";
            return job;
        }
    }
    else
    {
        const std::string from_file = wallet_coin();
        if (!from_file.empty())
            coin = lower_token(from_file.c_str());
    }
    const CoinId picked = classify_coin(coin);
    if (picked.kind == CoinKind::KawPow)
        job.coin = picked.code;
    else if (picked.kind == CoinKind::Pearl)
    {
        job.coin = picked.code;
        if (!pearl_reference_matched())
        {
            job.error_what = "error pearl";
            job.error_detail = pearl_block_reason();
            return job;
        }
    }
    else if (other_algorithm(coin))
    {
        job.error_what = "error algorithm";
        job.error_detail = "this build hashes KawPow only";
        return job;
    }
    else
    {
        job.error_what = "error coin";
        job.error_detail = "unknown coin";
        return job;
    }

    bool block_set = false;
    if (argc >= 3 && argv[2] && argv[2][0])
    {
        uint64_t value = 0;
        if (!parse_u64(argv[2], value) || value > 2000000000ull)
        {
            job.error_what = "error block";
            job.error_detail = "block height is not usable";
            return job;
        }
        job.block = static_cast<int>(value);
        block_set = true;
    }
    if (argc >= 4 && argv[3] && argv[3][0])
    {
        const std::string algo = lower_token(argv[3]);
        if (algo != "kawpow")
        {
            job.error_what = "error algorithm";
            job.error_detail = "this build hashes KawPow only";
            return job;
        }
    }
    if (!block_set)
    {
        if (picked.kind == CoinKind::KawPow)
        {
            job.pool = true;
            job.block = 0;
            job.fast = false;
            return job;
        }
        job.error_what = "error block";
        job.error_detail = "block height is missing";
        return job;
    }
    const uint64_t period = static_cast<uint64_t>(job.block) / 3u;
    job.fast = period == static_cast<uint64_t>(kPeriodBlock) / 3u;
    return job;
}

bool arch_supported(int major, int minor)
{
    const int arch = major * 10 + minor;
    for (int i = 0; i < kGpuArchCount; ++i)
    {
        if (kGpuArchs[i] == arch)
            return true;
    }
    return false;
}

std::string arch_list()
{
    std::string list;
    for (int i = 0; i < kGpuArchCount; ++i)
    {
        if (i)
            list += ", ";
        list += std::to_string(kGpuArchs[i]);
    }
    return list;
}

std::string gpu_temp()
{
    SECURITY_ATTRIBUTES security{};
    security.nLength = sizeof(security);
    security.bInheritHandle = TRUE;
    HANDLE read = nullptr;
    HANDLE write = nullptr;
    if (!CreatePipe(&read, &write, &security, 0))
        return "n/a";
    SetHandleInformation(read, HANDLE_FLAG_INHERIT, 0);

    STARTUPINFOA startup{};
    startup.cb = sizeof(startup);
    startup.dwFlags = STARTF_USESTDHANDLES | STARTF_USESHOWWINDOW;
    startup.wShowWindow = SW_HIDE;
    startup.hStdOutput = write;
    startup.hStdError = write;
    PROCESS_INFORMATION process{};
    char command[] = "nvidia-smi --query-gpu=temperature.gpu --format=csv,noheader,nounits";
    const BOOL started =
        CreateProcessA(nullptr, command, nullptr, nullptr, TRUE, CREATE_NO_WINDOW, nullptr, nullptr, &startup, &process);
    CloseHandle(write);
    if (!started)
    {
        CloseHandle(read);
        return "n/a";
    }
    if (WaitForSingleObject(process.hProcess, 2000) != WAIT_OBJECT_0)
        TerminateProcess(process.hProcess, 1);

    std::string output;
    char buffer[80];
    DWORD got = 0;
    while (output.size() < 64 && ReadFile(read, buffer, sizeof(buffer), &got, nullptr) && got > 0)
        output.append(buffer, buffer + got);
    CloseHandle(process.hThread);
    CloseHandle(process.hProcess);
    CloseHandle(read);

    int value = -1;
    if (std::sscanf(output.c_str(), " %d", &value) != 1 || value < 0 || value > 150)
        return "n/a";
    return std::to_string(value);
}

constexpr unsigned long long bswap64_ref(unsigned long long x)
{
    x = ((x & 0x00ff00ff00ff00ffull) << 8) | ((x & 0xff00ff00ff00ff00ull) >> 8);
    x = ((x & 0x0000ffff0000ffffull) << 16) | ((x & 0xffff0000ffff0000ull) >> 16);
    x = (x << 32) | (x >> 32);
    return x;
}

void stamp(char* out, size_t n)
{
    SYSTEMTIME st{};
    GetLocalTime(&st);
    std::snprintf(out, n, "%04u-%02u-%02u %02u:%02u:%02u", st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute,
        st.wSecond);
}

void write_run(bool collecting, int minute, double rate, double kernel, const std::string& temp,
    const std::string& coin, int block, int lap, const std::string& program, int accepted, int rejected, int stale)
{
    char mark[512];
    if (collecting)
        std::snprintf(mark, sizeof(mark),
            "running collecting temp %s coin %s block %d lap %d program %s accepted %d rejected %d stale %d",
            temp.c_str(), coin.c_str(), block, lap, program.c_str(), accepted, rejected, stale);
    else
        std::snprintf(mark, sizeof(mark),
            "running minute %d rate %.2f kernel %.0f temp %s coin %s block %d lap %d program %s accepted %d rejected %d stale %d",
            minute, rate, kernel, temp.c_str(), coin.c_str(), block, lap, program.c_str(), accepted, rejected, stale);
    stage(mark);
}
} // namespace

static_assert(bswap64_ref(0x0000ffff00000000ull) == 0x00000000ffff0000ull, "bswap64");
static_assert(bswap64_ref(0x0102030405060708ull) == 0x0807060504030201ull, "bswap64 bytes");
static_assert(sizeof(DashHit) == 80, "DashHit");

static LONG WINAPI dash_crash(EXCEPTION_POINTERS* info)
{
    if (FILE* crash = std::fopen("build\\crash.txt", "w"))
    {
        std::fprintf(crash, "exception %08lx\n",
            info && info->ExceptionRecord ? info->ExceptionRecord->ExceptionCode : 0);
        std::fclose(crash);
    }
    return EXCEPTION_CONTINUE_SEARCH;
}

int main(int argc, char** argv)
{
    SetUnhandledExceptionFilter(dash_crash);
    setvbuf(stdout, nullptr, _IONBF, 0);
    deck::enable();
    deck::hide_cursor();
    SetPriorityClass(GetCurrentProcess(), BELOW_NORMAL_PRIORITY_CLASS);
    SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX);

    const Job job = parse_job(argc, argv);
    if (!job.error_what.empty())
        hold(job.error_what.c_str(), job.error_detail);

    PoolSession pool;
    PoolWork work;
    std::string worker_name = "dash";
    if (job.pool)
    {
        std::string error;
        if (!pool.open(error))
            hold("error wallet", error);
        worker_name = pool.worker();
        const auto wait_start = std::chrono::steady_clock::now();
        while (!pool.wait_work(work, 400, error))
        {
            if (!error.empty())
            {
                const char* token = "error pool";
                if (error.find("seed") != std::string::npos)
                    token = "error seed";
                else if (error.find("target") != std::string::npos)
                    token = "error target";
                else if (error.find("wallet") != std::string::npos || error.find("address") != std::string::npos ||
                         error.find("worker") != std::string::npos || error.find("stratum") != std::string::npos ||
                         error.find("fee") != std::string::npos)
                    token = "error wallet";
                pool.close();
                hold(token, error);
            }
            const auto secs = std::chrono::duration_cast<std::chrono::seconds>(
                                  std::chrono::steady_clock::now() - wait_start)
                                  .count();
            if (secs >= 30)
            {
                pool.close();
                hold("error pool", "pool did not send a block");
            }
            deck::home();
            deck::banner();
            deck::rule();
            deck::line("worker", worker_name);
            deck::line("coin", job.coin);
            deck::line("status", "waiting for block    " + std::to_string(secs) + " s", "\x1b[38;5;195m");
            deck::rule();
            std::fputs("\x1b[J", stdout);
            std::fflush(stdout);
            stage("waiting for block");
        }
    }

    cudaError_t flags = cudaSetDeviceFlags(cudaDeviceScheduleBlockingSync);
    (void)flags;
    int device_count = 0;
    cudaError_t err = cudaGetDeviceCount(&device_count);
    if (err != cudaSuccess || device_count < 1)
        hold("error device", "NVIDIA CUDA required. This build does not run on AMD or macOS.");
    err = cudaSetDevice(0);
    if (err != cudaSuccess)
        hold("error device", "NVIDIA CUDA required. This build does not run on AMD or macOS.");

    cudaDeviceProp prop{};
    if (cudaGetDeviceProperties(&prop, 0) != cudaSuccess)
        hold("error device", "could not read the CUDA device");
    const std::string device =
        std::string(prop.name) + "  sm " + std::to_string(prop.major) + "." + std::to_string(prop.minor);
    if (!arch_supported(prop.major, prop.minor))
        hold("error device", device + "\n     this build has sm " + arch_list());

    cudaStream_t stream = nullptr;
    int least_priority = 0;
    int greatest_priority = 0;
    if (cudaDeviceGetStreamPriorityRange(&least_priority, &greatest_priority) == cudaSuccess)
        cudaStreamCreateWithPriority(&stream, cudaStreamNonBlocking, least_priority);

    int block = job.pool ? work.height : job.block;
    const bool fast_path = job.pool ? false : job.fast;
    const std::string coin_name = job.coin;
    std::string program_name = fast_path ? std::string("fast") : std::string("interpreted");
    std::unique_ptr<PeriodProgram> periods;
    if (job.pool)
    {
        periods.reset(new PeriodProgram(prop.major, prop.minor));
        const uint64_t period = static_cast<uint64_t>(block) / 3u;
        periods->want(period, true);
        periods->want(period + 1u, false);
    }
    const int epoch = ethash::get_epoch_number(block);
    std::string block_line = std::to_string(block) + "    epoch " + std::to_string(epoch);
    const int shown_fee = job.pool ? pool.fee_bps() : kFeeBps;
    char fee_buf[32];
    if (shown_fee <= 0)
        std::snprintf(fee_buf, sizeof(fee_buf), "0%%");
    else
        std::snprintf(fee_buf, sizeof(fee_buf), "%d.%02d%%", shown_fee / 100, shown_fee % 100);
    const std::string fee_line = fee_buf;

    auto show = [&](const std::string& device_line, const std::string& dataset, const std::string& l1,
                    const std::string& v1, const std::string& l2, const std::string& v2,
                    const std::string& status, const char* color) {
        deck::home();
        deck::banner();
        deck::rule();
        deck::line("worker", worker_name);
        if (!device_line.empty())
            deck::line("device", device_line);
        deck::line("coin", coin_name);
        deck::line("block", block_line);
        deck::line("program", program_name);
        if (!dataset.empty())
            deck::line("dataset", dataset);
        if (!l1.empty())
            deck::line(l1.c_str(), v1);
        if (!l2.empty())
            deck::line(l2.c_str(), v2);
        deck::line("fee", fee_line);
        std::string pay;
        std::string gap;
        if (deck_quotes(coin_name, 0, pay, gap))
        {
            deck::line("pay", pay);
            deck::line("pearl gap", gap);
        }
        else
        {
            deck::line("pay", "waiting");
            deck::line("pearl gap", "waiting");
        }
        deck::line("status", status, color);
        deck::rule();
        std::fputs("\x1b[J", stdout);
        std::fflush(stdout);
    };

    const auto boot = std::chrono::steady_clock::now();
    std::atomic<bool> cache_ready{false};
    ethash::epoch_context* ctx = nullptr;
    std::thread cache_thread([&] {
        auto built = ethash::create_epoch_context(epoch);
        ctx = built.release();
        cache_ready.store(true);
    });
    while (!cache_ready.load())
    {
        const auto secs = std::chrono::duration_cast<std::chrono::seconds>(
                              std::chrono::steady_clock::now() - boot)
                              .count();
        const std::string state = "building light cache    " + std::to_string(secs) + " s";
        show("", "", "", "", "", "", state, "\x1b[38;5;195m");
        stage(state.c_str());
        Sleep(200);
    }
    cache_thread.join();
    if (!ctx)
        hold("light cache", "allocation failed");
    stage("light cache ready");

    const uint32_t num_cache = (uint32_t)ctx->light_cache_num_items;
    const uint32_t num_items = (uint32_t)(ctx->full_dataset_num_items / 2);
    const uint32_t hash512_count = num_items * 4u;
    const size_t cache_bytes = (size_t)num_cache * 64u;
    const size_t dag_bytes = (size_t)num_items * 256ull;
    const std::string dataset_mb = std::to_string(dag_bytes / (1024ull * 1024ull)) + " MB";
    if (num_cache == 0 || hash512_count < 4)
        hold("dataset", "light cache is empty");
    if (dag_bytes + (256ull << 20) > prop.totalGlobalMem)
        hold("error dataset", dataset_mb + " does not fit this GPU");

    show(device, dataset_mb, "", "", "", "", "allocating dataset", "\x1b[38;5;195m");
    stage("allocating dataset");

    uint32_t* d_cache = nullptr;
    uint32_t* d_dag = nullptr;
    err = cudaMalloc(&d_cache, cache_bytes);
    if (err != cudaSuccess)
        hold("cache alloc", cudaGetErrorString(err));
    err = cudaMalloc(&d_dag, dag_bytes);
    if (err != cudaSuccess)
    {
        cudaFree(d_cache);
        hold("dataset alloc", std::string(cudaGetErrorString(err)) + "\n     device memory is in use");
    }
    err = cudaMemcpyAsync(d_cache, ctx->light_cache, cache_bytes, cudaMemcpyHostToDevice, stream);
    if (err != cudaSuccess)
        hold("cache copy", cudaGetErrorString(err));
    err = cudaStreamSynchronize(stream);
    if (err != cudaSuccess)
        hold("cache copy", cudaGetErrorString(err));

    stage("checking dataset item 0");
    show(device, dataset_mb, "check", "dataset item 0", "", "", "checking dataset item 0", "\x1b[38;5;195m");
    fill_dag_kernel<<<1, 32, 0, stream>>>(d_dag, d_cache, num_cache, 0, 4);
    err = cudaStreamSynchronize(stream);
    if (err != cudaSuccess)
        hold("dataset item 0", cudaGetErrorString(err));

    uint32_t gpu_item[64];
    err = cudaMemcpyAsync(gpu_item, d_dag, sizeof(gpu_item), cudaMemcpyDeviceToHost, stream);
    if (err == cudaSuccess)
        err = cudaStreamSynchronize(stream);
    if (err != cudaSuccess)
        hold("dataset copy", cudaGetErrorString(err));

    const ethash::hash2048 cpu_item = ethash::calculate_dataset_item_2048(*ctx, 0);
    if (std::memcmp(gpu_item, cpu_item.word32s, sizeof(gpu_item)) != 0)
    {
        hold("hash mismatch", "dataset item 0\n     gpu " + hex_words(gpu_item, 8) + "\n     cpu " +
                                  hex_words(cpu_item.word32s, 8));
    }

    ethash::hash256 header{};
    DashHeader hdr{};
    ethash::hash256 cpu_final{};
    ethash::hash256 cpu_mix{};
    std::atomic<bool> cpu_done{false};
    std::thread cpu;
    if (!job.pool)
    {
        for (int i = 0; i < 32; ++i)
            header.bytes[i] = (uint8_t)(i * 7 + 3);
        std::memcpy(hdr.w, header.word32s, sizeof(hdr.w));
        cpu = std::thread([&] {
            const auto res = progpow::hash(*ctx, block, header, 0);
            cpu_final = res.final_hash;
            cpu_mix = res.mix_hash;
            cpu_done.store(true);
        });
    }
    else
    {
        std::memcpy(header.word32s, work.header, 32);
        std::memcpy(hdr.w, work.header, 32);
    }

    // Short launches, then 20 ms idle, so the 2 second GPU watchdog can preempt.
    const uint32_t chunk = 2048;
    auto burst = std::chrono::steady_clock::now();
    auto last_draw = burst - std::chrono::seconds(1);
    int launches = 0;
    for (uint32_t base = 4; base < hash512_count; base += chunk)
    {
        const uint32_t n = std::min(chunk, hash512_count - base);
        const int blocks = (int)((n + 127u) / 128u);
        if ((launches++ % 32) == 0)
        {
            if (job.pool)
            {
                PoolWork live;
                if (pool.latest(live) && live.epoch != epoch)
                {
                    if (cpu.joinable())
                        cpu.join();
                    cudaFree(d_cache);
                    cudaFree(d_dag);
                    pool.close();
                    std::fputs("\nblock epoch changed, restarting dataset\n", stdout);
                    std::fflush(stdout);
                    stage("error epoch");
                    return 3;
                }
                if (pool.latest(live))
                {
                    if (live.height != block)
                    {
                        block = live.height;
                        block_line = std::to_string(block) + "    epoch " + std::to_string(epoch);
                    }
                    if (periods)
                    {
                        const uint64_t period = static_cast<uint64_t>(live.height) / 3u;
                        periods->want(period, true);
                        periods->want(period + 1u, false);
                    }
                }
            }
            char mark[160];
            const int pct = (int)((uint64_t)base * 100ull / hash512_count);
            std::snprintf(mark, sizeof(mark),
                "running collecting temp n/a coin %s block %d lap 0 program %s accepted 0 rejected 0 stale 0",
                coin_name.c_str(), block, program_name.c_str());
            stage(mark);
        }
        fill_dag_kernel<<<blocks, 128, 0, stream>>>(d_dag, d_cache, num_cache, base, n);
        err = cudaStreamSynchronize(stream);
        if (err != cudaSuccess)
        {
            if (cpu.joinable())
                cpu.join();
            hold("dataset", cudaGetErrorString(err));
        }
        const auto now = std::chrono::steady_clock::now();
        const int pct = (int)(((uint64_t)base + n) * 100ull / hash512_count);
        if (now - last_draw > std::chrono::milliseconds(400))
        {
            last_draw = now;
            show(device, dataset_mb + "    " + std::to_string(pct) + "%", "", "", "", "", "building dataset",
                "\x1b[38;5;195m");
        }
        if (now - burst > std::chrono::milliseconds(150))
        {
            Sleep(20);
            burst = std::chrono::steady_clock::now();
        }
    }
    cudaFree(d_cache);
    d_cache = nullptr;
    stage("dataset 100%");
    show(device, dataset_mb + "    100%", "check", "dataset item 0 matches", "", "", "dataset ready",
        "\x1b[38;5;150m");

    uint32_t* d_final = nullptr;
    uint32_t* d_mix = nullptr;
    if (cudaMalloc(&d_final, 32) != cudaSuccess || cudaMalloc(&d_mix, 32) != cudaSuccess)
    {
        if (cpu.joinable())
            cpu.join();
        hold("verify alloc", "result buffer allocation failed");
    }
    if (job.pool)
    {
        PoolWork live;
        if (!pool.latest(live))
        {
            pool.close();
            hold("error pool", "pool job was lost");
        }
        if (live.epoch != epoch)
        {
            pool.close();
            std::fputs("\nblock epoch changed, restarting dataset\n", stdout);
            std::fflush(stdout);
            stage("error epoch");
            return 3;
        }
        work = live;
        block = work.height;
        block_line = std::to_string(block) + "    epoch " + std::to_string(epoch);
        std::memcpy(header.word32s, work.header, 32);
        std::memcpy(hdr.w, work.header, 32);
        err = cudaMemcpyToSymbol(g_target, work.target, sizeof(work.target));
        if (err != cudaSuccess)
        {
            pool.close();
            hold("error target", cudaGetErrorString(err));
        }
    }
    if (!fast_path)
    {
        RoundOps rounds[64];
        build_kawpow_program(static_cast<uint64_t>(block), rounds);
        err = cudaMemcpyToSymbol(g_rounds, rounds, sizeof(rounds));
        if (err != cudaSuccess)
        {
            if (cpu.joinable())
                cpu.join();
            hold("error program", cudaGetErrorString(err));
        }
    }
    if (job.pool && !cpu.joinable())
    {
        cpu_done.store(false);
        cpu = std::thread([&] {
            const auto res = progpow::hash(*ctx, block, header, 0);
            cpu_final = res.final_hash;
            cpu_mix = res.mix_hash;
            cpu_done.store(true);
        });
    }
    stage("verifying nonce 0");
    if (fast_path)
        burn_kernel<<<1, 32, 0, stream>>>(d_dag, num_items, hdr, 0, 1, nullptr, d_final, d_mix);
    else
        burn_kernel_interp<<<1, 32, 0, stream>>>(d_dag, num_items, hdr, 0, 1, nullptr, d_final, d_mix, nullptr);
    err = cudaStreamSynchronize(stream);
    if (err != cudaSuccess)
    {
        if (cpu.joinable())
            cpu.join();
        hold("verify", cudaGetErrorString(err));
    }

    uint32_t gpu_final[8];
    uint32_t gpu_mix[8];
    cudaMemcpyAsync(gpu_final, d_final, 32, cudaMemcpyDeviceToHost, stream);
    cudaMemcpyAsync(gpu_mix, d_mix, 32, cudaMemcpyDeviceToHost, stream);
    err = cudaStreamSynchronize(stream);
    if (err != cudaSuccess)
    {
        if (cpu.joinable())
            cpu.join();
        hold("verify copy", cudaGetErrorString(err));
    }

    const auto wait_ref = std::chrono::steady_clock::now();
    while (!cpu_done.load())
    {
        const auto secs = std::chrono::duration_cast<std::chrono::seconds>(
                              std::chrono::steady_clock::now() - wait_ref)
                              .count();
        show(device, dataset_mb, "check", "dataset item 0 matches", "", "",
            "cpu reference    " + std::to_string(secs) + " s", "\x1b[38;5;195m");
        stage("cpu reference");
        Sleep(200);
    }
    cpu.join();

    const bool final_ok = std::memcmp(gpu_final, cpu_final.word32s, 32) == 0;
    const bool mix_ok = std::memcmp(gpu_mix, cpu_mix.word32s, 32) == 0;
    if (FILE* verify = std::fopen("build\\verify.txt", "w"))
    {
        std::fprintf(verify, "block %d epoch %d seed_field %d nonce0 %s\n", block, epoch,
            job.pool ? work.seed_field : 0, (final_ok && mix_ok) ? "match" : "mismatch");
        std::fclose(verify);
    }
    if (!final_ok || !mix_ok)
    {
        pool.close();
        hold("hash mismatch", "nonce 0\n     gpu final " + hex_words(gpu_final, 8) + "\n     cpu final " +
                                  hex_words(cpu_final.word32s, 8) + "\n     gpu mix   " + hex_words(gpu_mix, 8) +
                                  "\n     cpu mix   " + hex_words(cpu_mix.word32s, 8));
    }

    int sm = 1;
    cudaDeviceGetAttribute(&sm, cudaDevAttrMultiProcessorCount, 0);
    const int grid = sm * 4;
    const int slots = grid * 16;
    uint32_t* d_sink = nullptr;
    if (cudaMalloc(&d_sink, (size_t)slots * sizeof(uint32_t)) != cudaSuccess)
        hold("buffer alloc", "hash sink allocation failed");

    DashHit* d_hit = nullptr;
    if (job.pool && cudaMalloc(&d_hit, sizeof(DashHit)) != cudaSuccess)
    {
        pool.close();
        hold("buffer alloc", "share buffer allocation failed");
    }
    uint32_t* d_cmp_final_i = nullptr;
    uint32_t* d_cmp_final_f = nullptr;
    uint32_t* d_cmp_mix_i = nullptr;
    uint32_t* d_cmp_mix_f = nullptr;
    if (job.pool && (cudaMalloc(&d_cmp_final_i, 32) != cudaSuccess || cudaMalloc(&d_cmp_final_f, 32) != cudaSuccess ||
                        cudaMalloc(&d_cmp_mix_i, 32) != cudaSuccess || cudaMalloc(&d_cmp_mix_f, 32) != cudaSuccess))
    {
        pool.close();
        hold("buffer alloc", "program check allocation failed");
    }

    bool fast_on = false;
    auto time_burn = [&](uint32_t launch_count, uint64_t nonce_base, DashHit* hit, float& ms) -> cudaError_t {
        if (hit)
            cudaMemsetAsync(hit, 0, sizeof(DashHit), stream);
        cudaEvent_t a, b;
        cudaEventCreate(&a);
        cudaEventCreate(&b);
        cudaEventRecord(a, stream);
        cudaError_t queued = cudaSuccess;
        if (fast_on && periods)
        {
            PeriodLaunch launch{};
            launch.dag = d_dag;
            launch.num_items = num_items;
            std::memcpy(launch.header, hdr.w, 32);
            launch.nonce_base = nonce_base;
            launch.iters = launch_count;
            launch.sink = d_sink;
            launch.hit = hit;
            launch.grid = grid;
            launch.stream = stream;
            queued = periods->launch(launch);
        }
        else if (fast_path)
            burn_kernel<<<grid, 256, 0, stream>>>(d_dag, num_items, hdr, nonce_base, launch_count, d_sink, nullptr,
                nullptr);
        else
            burn_kernel_interp<<<grid, 256, 0, stream>>>(d_dag, num_items, hdr, nonce_base, launch_count, d_sink,
                nullptr, nullptr, hit);
        if (queued == cudaSuccess && !(fast_on && periods))
            queued = cudaGetLastError();
        cudaEventRecord(b, stream);
        cudaError_t sync = cudaEventSynchronize(b);
        ms = 0.f;
        if (sync == cudaSuccess)
            cudaEventElapsedTime(&ms, a, b);
        cudaEventDestroy(a);
        cudaEventDestroy(b);
        if (queued != cudaSuccess)
            return queued;
        return sync;
    };

    stage("measuring");
    show(device, dataset_mb, "check", "nonce 0 matches reference", "", "", "measuring hash rate",
        "\x1b[38;5;195m");
    float ms = 0;
    err = time_burn(8, 1ull << 20, nullptr, ms);
    if (err != cudaSuccess)
        hold("measure", cudaGetErrorString(err));

    uint32_t iters = 8;
    const auto started = std::chrono::steady_clock::now();
    auto window_start = started;
    auto last_status = started;
    int lap = 0;
    int minute_index = 0;
    bool have_minute = false;
    double shown_rate = 0;
    double shown_kernel = 0;
    std::string shown_temp = gpu_temp();
    double hash_sum = 0;
    double kernel_sum = 0;
    int kernel_n = 0;
    int accepted = 0;
    int rejected = 0;
    int stale = 0;
    int target_rejects = 0;
    int hits_window = 0;
    auto hits_start = started;
    auto disconnected_at = started;
    bool saw_disconnect = false;
    bool prefix_on = false;
    uint64_t cursor = ((uint64_t)GetTickCount64() << 20) ^ 0x9e3779b97f4a7c15ull;
    if (cursor < 2)
        cursor = 2;
    uint64_t loaded_gen = job.pool ? work.generation : 0;
    uint64_t loaded_period = (uint64_t)block / 3u;
    std::string loaded_job = job.pool ? work.job_id : std::string();

    struct HitCheck {
        int height = 0;
        uint64_t nonce = 0;
        uint32_t final_hash[8]{};
        uint32_t mix[8]{};
        uint32_t header_words[8]{};
        uint32_t target[8]{};
        std::string job_id;
    };
    std::mutex hit_mu;
    std::condition_variable hit_cv;
    bool hit_stop = false;
    bool hit_waiting = false;
    HitCheck hit_pending;
    std::thread checker;
    if (job.pool)
    {
        checker = std::thread([&] {
            for (;;)
            {
                HitCheck pending;
                {
                    std::unique_lock<std::mutex> lock(hit_mu);
                    hit_cv.wait(lock, [&] { return hit_stop || hit_waiting; });
                    if (!hit_waiting)
                        return;
                    pending = hit_pending;
                    hit_waiting = false;
                    if (hit_stop)
                        return;
                }
                ethash::hash256 hdr_hash{};
                std::memcpy(hdr_hash.word32s, pending.header_words, 32);
                const auto res = progpow::hash(*ctx, pending.height, hdr_hash, pending.nonce);
                const bool same = std::memcmp(res.final_hash.word32s, pending.final_hash, 32) == 0 &&
                                  std::memcmp(res.mix_hash.word32s, pending.mix, 32) == 0;
                ethash::hash256 boundary{};
                std::memcpy(boundary.word32s, pending.target, 32);
                if (!same)
                    pool.local_note(ShareKind::Rejected, "hash mismatch");
                else if (!ethash::is_less_or_equal(res.final_hash, boundary))
                    pool.local_note(ShareKind::Rejected, "target");
                else
                    pool.submit(pending.job_id, pending.nonce, pending.header_words, pending.mix);
            }
        });
    }

    std::fputs("\x1b[2J\x1b[H", stdout);
    deck::banner();
    deck::rule();
    deck::line("worker", worker_name);
    deck::line("device", device);
    deck::line("coin", coin_name);
    deck::line("program", program_name);
    deck::line("fee", fee_line);
    deck::line("check", "nonce 0 matches reference", "\x1b[38;5;150m");
    deck::rule();
    std::fflush(stdout);

    FILE* report = std::fopen("build\\report.log", "a");
    auto commit = [&](const std::string& text) {
        std::fputs("\r\x1b[2K", stdout);
        std::fputs(text.c_str(), stdout);
        std::fputc('\n', stdout);
        std::fflush(stdout);
        if (report)
        {
            std::fputs(text.c_str(), report);
            std::fputc('\n', report);
            std::fflush(report);
        }
    };
    auto live_line = [&](const std::string& text) {
        char buf[180];
        std::snprintf(buf, sizeof(buf), "%-140.140s", text.c_str());
        std::fputs("\r", stdout);
        std::fputs(deck::paint("\x1b[38;5;87m"), stdout);
        std::fputs(buf, stdout);
        std::fputs(deck::reset(), stdout);
        std::fflush(stdout);
    };
    auto stop_checker = [&] {
        {
            std::lock_guard<std::mutex> lock(hit_mu);
            hit_stop = true;
        }
        hit_cv.notify_all();
        if (checker.joinable())
            checker.join();
        if (report)
        {
            std::fclose(report);
            report = nullptr;
        }
        pool.close();
    };

    char clock[40];
    auto kernels_match = [&]() -> bool {
        if (!periods)
            return false;
        cudaMemsetAsync(d_cmp_final_i, 0, 32, stream);
        cudaMemsetAsync(d_cmp_final_f, 0, 32, stream);
        cudaMemsetAsync(d_cmp_mix_i, 0, 32, stream);
        cudaMemsetAsync(d_cmp_mix_f, 0, 32, stream);
        burn_kernel_interp<<<1, 256, 0, stream>>>(d_dag, num_items, hdr, 17ull, 1, nullptr, d_cmp_final_i, d_cmp_mix_i,
            nullptr);
        PeriodLaunch probe{};
        probe.dag = d_dag;
        probe.num_items = num_items;
        std::memcpy(probe.header, hdr.w, 32);
        probe.nonce_base = 17ull;
        probe.iters = 1;
        probe.final_out = d_cmp_final_f;
        probe.mix_out = d_cmp_mix_f;
        probe.grid = 1;
        probe.stream = stream;
        if (periods->launch(probe) != cudaSuccess)
            return false;
        if (cudaStreamSynchronize(stream) != cudaSuccess)
            return false;
        uint32_t got_i[8]{};
        uint32_t got_f[8]{};
        uint32_t mix_i[8]{};
        uint32_t mix_f[8]{};
        if (cudaMemcpy(got_i, d_cmp_final_i, 32, cudaMemcpyDeviceToHost) != cudaSuccess ||
            cudaMemcpy(got_f, d_cmp_final_f, 32, cudaMemcpyDeviceToHost) != cudaSuccess ||
            cudaMemcpy(mix_i, d_cmp_mix_i, 32, cudaMemcpyDeviceToHost) != cudaSuccess ||
            cudaMemcpy(mix_f, d_cmp_mix_f, 32, cudaMemcpyDeviceToHost) != cudaSuccess)
            return false;
        uint32_t nonzero = 0;
        for (int i = 0; i < 8; ++i)
            nonzero |= got_i[i];
        return nonzero != 0 && std::memcmp(got_i, got_f, 32) == 0 && std::memcmp(mix_i, mix_f, 32) == 0;
    };
    auto adopt_fast = [&]() {
        fast_on = true;
        program_name = "fast";
        stamp(clock, sizeof(clock));
        char line[160];
        std::snprintf(line, sizeof(line), "%s  program fast  period %llu", clock,
            static_cast<unsigned long long>(loaded_period));
        commit(line);
    };
    auto sync_program = [&]() {
        if (!periods)
            return;
        periods->want(loaded_period, true);
        periods->want(loaded_period + 1ull, false);
        const std::string note = periods->pull_note();
        if (!note.empty())
            commit(note);
        const auto engage = [&]() -> bool {
            if (!kernels_match())
            {
                periods->reject_current();
                fast_on = false;
                program_name = "interpreted";
                iters = 8;
                commit("program compile rejected");
                return false;
            }
            adopt_fast();
            return true;
        };
        if (fast_on && periods->period() != loaded_period)
        {
            periods->unload();
            fast_on = false;
            program_name = "interpreted";
            if (!periods->prepare(loaded_period, work.target))
                iters = 8;
            else
                engage();
            return;
        }
        if (!fast_on && periods->prepare(loaded_period, work.target))
            engage();
        else if (fast_on)
            periods->set_target(work.target);
    };
    stamp(clock, sizeof(clock));
    char opened[240];
    std::snprintf(opened, sizeof(opened), "%s  search  block %d  epoch %d  accepted 0  rejected 0  stale 0", clock,
        block, epoch);
    commit(opened);
    write_run(true, 0, 0, 0, shown_temp, coin_name, block, 0, program_name, 0, 0, 0);
    if (periods)
    {
        sync_program();
        if (!fast_on)
            commit("compiling period program");
    }

    for (;;)
    {
        if (job.pool)
        {
            PoolWork live;
            if (pool.latest(live))
            {
                if (live.epoch != epoch)
                {
                    commit("block epoch changed, restarting dataset");
                    stop_checker();
                    return 3;
                }
                if (live.generation != loaded_gen)
                {
                    if (live.period != loaded_period)
                    {
                        RoundOps rounds[64];
                        build_kawpow_program((uint64_t)live.height, rounds);
                        err = cudaMemcpyToSymbol(g_rounds, rounds, sizeof(rounds));
                        if (err != cudaSuccess)
                        {
                            commit(std::string("program ") + cudaGetErrorString(err));
                            Sleep(1000);
                            continue;
                        }
                        loaded_period = live.period;
                        stamp(clock, sizeof(clock));
                        char period_line[180];
                        std::snprintf(period_line, sizeof(period_line), "%s  block %d  period %llu", clock, live.height,
                            (unsigned long long)live.period);
                        commit(period_line);
                    }
                    err = cudaMemcpyToSymbol(g_target, live.target, sizeof(live.target));
                    if (err != cudaSuccess)
                    {
                        commit(std::string("target ") + cudaGetErrorString(err));
                        Sleep(1000);
                        continue;
                    }
                    std::memcpy(hdr.w, live.header, 32);
                    block = live.height;
                    block_line = std::to_string(block) + "    epoch " + std::to_string(epoch);
                    loaded_job = live.job_id;
                    loaded_gen = live.generation;
                    work = live;
                }
            }
            if (!pool.connected())
            {
                if (!saw_disconnect)
                {
                    saw_disconnect = true;
                    disconnected_at = std::chrono::steady_clock::now();
                }
                else if (std::chrono::steady_clock::now() - disconnected_at > std::chrono::seconds(20))
                {
                    commit("pool disconnected, restarting");
                    stop_checker();
                    return 4;
                }
            }
            else
                saw_disconnect = false;
            if (pool.nonce_prefix() && !prefix_on)
            {
                prefix_on = true;
                cursor = 1;
                commit("nonce prefix on");
            }
            sync_program();
        }

        const uint64_t nonce_base = job.pool ? pool.decorate(cursor) : (1ull << 20);
        uint32_t launch_iters = iters;
        if (job.pool && prefix_on)
        {
            const uint32_t low = (uint32_t)(cursor & 0xffffffffu);
            const uint64_t room = 0xffffffffu - (uint64_t)low;
            const uint64_t slot_step = (uint64_t)grid * 16ull;
            if (room < slot_step)
            {
                commit("nonce range exhausted, restarting");
                stop_checker();
                return 4;
            }
            launch_iters = (uint32_t)std::min<uint64_t>(launch_iters, std::max<uint64_t>(1, room / slot_step));
        }

        uint32_t launch_header[8]{};
        uint32_t launch_target[8]{};
        std::memcpy(launch_header, hdr.w, 32);
        if (job.pool)
            std::memcpy(launch_target, work.target, 32);
        const std::string launch_job = loaded_job;
        const int launch_height = block;

        const auto t0 = std::chrono::steady_clock::now();
        err = time_burn(launch_iters, nonce_base, d_hit, ms);
        const float wall = std::chrono::duration<float, std::milli>(std::chrono::steady_clock::now() - t0).count();
        if (err != cudaSuccess)
        {
            if (fast_on && periods)
            {
                periods->unload();
                fast_on = false;
                program_name = "interpreted";
                iters = 8;
                commit("program fast failed, using interpreted");
            }
            stamp(clock, sizeof(clock));
            commit(std::string(clock) + "  cuda error, retrying  " + cudaGetErrorString(err));
            stage("cuda error");
            Sleep(1000);
            continue;
        }
        const float used = ms >= 0.05f ? ms : wall;
        ++lap;
        if (job.pool)
            cursor += (uint64_t)grid * 16ull * launch_iters;
        hash_sum += (double)grid * 16.0 * (double)launch_iters;
        if (used >= 0.05f)
        {
            kernel_sum += used;
            ++kernel_n;
        }
        if (launch_iters == iters)
        {
            if (used > 450.f && iters > 8)
            {
                const uint32_t scaled = (uint32_t)((double)iters * 400.0 / (double)used);
                iters = std::max(8u, scaled);
            }
            else if (used >= 0.05f && used < 250.f && iters < 4096u)
            {
                const uint32_t next = iters * 2u;
                const float projected = used * (float)next / (float)iters;
                if (projected < 400.f)
                    iters = next;
            }
        }

        if (job.pool && d_hit)
        {
            DashHit host_hit{};
            if (cudaMemcpy(&host_hit, d_hit, sizeof(host_hit), cudaMemcpyDeviceToHost) == cudaSuccess && host_hit.found)
            {
                const auto hit_now = std::chrono::steady_clock::now();
                if (hit_now - hits_start > std::chrono::seconds(10))
                {
                    hits_start = hit_now;
                    hits_window = 0;
                }
                if (++hits_window > 3)
                {
                    commit("share check stopped, target is matching too often");
                    stop_checker();
                    return 6;
                }
                std::lock_guard<std::mutex> lock(hit_mu);
                if (!hit_waiting)
                {
                    hit_pending.height = launch_height;
                    hit_pending.nonce = host_hit.nonce;
                    std::memcpy(hit_pending.final_hash, host_hit.final_hash, 32);
                    std::memcpy(hit_pending.mix, host_hit.mix, 32);
                    std::memcpy(hit_pending.header_words, launch_header, 32);
                    std::memcpy(hit_pending.target, launch_target, 32);
                    hit_pending.job_id = launch_job;
                    hit_waiting = true;
                    hit_cv.notify_one();
                }
            }
        }

        if (job.pool)
            pool.counts(accepted, rejected, stale);
        ShareNote note;
        while (job.pool && pool.take_note(note))
        {
            pool.counts(accepted, rejected, stale);
            stamp(clock, sizeof(clock));
            const char* kind = "rejected";
            if (note.kind == ShareKind::Accepted)
                kind = "accepted";
            else if (note.kind == ShareKind::Stale)
                kind = "stale";
            std::string label = std::string("share ") + kind;
            if (!note.text.empty() && note.text != "accepted" && note.text != "stale" && note.text != "pool")
                label += " " + note.text;
            char share_line[240];
            std::snprintf(share_line, sizeof(share_line),
                "%s  %s  block %d  accepted %d  rejected %d  stale %d", clock, label.c_str(), block, accepted,
                rejected, stale);
            commit(share_line);
            write_run(!have_minute, minute_index, shown_rate, shown_kernel, shown_temp, coin_name, block, lap,
                program_name, accepted, rejected, stale);
            if (note.text == "hash mismatch")
            {
                stop_checker();
                hold("hash mismatch", "share hash does not match the cpu reference");
            }
            if (note.text == "target" && ++target_rejects >= 3)
            {
                commit("share check stopped, gpu target does not match the pool target");
                stop_checker();
                return 6;
            }
        }

        const auto now = std::chrono::steady_clock::now();
        if (now - window_start >= std::chrono::seconds(60) && kernel_n > 0)
        {
            const double elapsed = std::chrono::duration<double>(now - window_start).count();
            shown_rate = hash_sum / elapsed / 1.0e6;
            shown_kernel = kernel_sum / (double)kernel_n;
            ++minute_index;
            have_minute = true;
            hash_sum = 0;
            kernel_sum = 0;
            kernel_n = 0;
            shown_temp = gpu_temp();
            stamp(clock, sizeof(clock));
            char minute_line[480];
            char temp_word[32];
            if (shown_temp == "n/a")
                std::snprintf(temp_word, sizeof(temp_word), "n/a");
            else
                std::snprintf(temp_word, sizeof(temp_word), "%s C", shown_temp.c_str());
            std::string pay;
            std::string gap;
            char pay_word[160] = "";
            if (deck_quotes(coin_name, shown_rate * 1.0e6, pay, gap))
                std::snprintf(pay_word, sizeof(pay_word), "  pay %s  %s", pay.c_str(), gap.c_str());
            std::snprintf(minute_line, sizeof(minute_line),
                "%s  rate %.2f MH/s  kernel %.0f ms  temp %s  block %d  accepted %d  rejected %d  stale %d  lap %d%s",
                clock, shown_rate, shown_kernel, temp_word, block, accepted, rejected, stale, lap, pay_word);
            commit(minute_line);
            write_run(false, minute_index, shown_rate, shown_kernel, shown_temp, coin_name, block, lap, program_name,
                accepted, rejected, stale);
            window_start = std::chrono::steady_clock::now();
            last_status = window_start;
        }
        else if (now - last_status >= std::chrono::seconds(2))
        {
            write_run(!have_minute, minute_index, shown_rate, shown_kernel, shown_temp, coin_name, block, lap,
                program_name, accepted, rejected, stale);
            last_status = now;
        }

        const double instant = used >= 0.05f
                                   ? ((double)grid * 16.0 * (double)launch_iters) / (double)used * 1000.0 / 1.0e6
                                   : shown_rate;
        char live[180];
        std::snprintf(live, sizeof(live),
            "lap %d  block %d  rate %.2f MH/s  kernel %.0f ms  accepted %d  rejected %d  stale %d", lap, block,
            instant, used, accepted, rejected, stale);
        live_line(live);
    }
}

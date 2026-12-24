// Device helpers for a period program. Concatenated after cuda_runtime.h.
// Not included by the miner binary. The unrolled rounds are inserted after this.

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

// Exact stand-in for n % d. magic is (~0ull / d) + 1, checked for every n on sample divisors.
__device__ __forceinline__ uint32_t dash_mod(uint32_t n, uint32_t d, uint64_t magic)
{
    uint64_t hi;
    asm volatile("mul.hi.u64 %0, %1, %2;" : "=l"(hi) : "l"((uint64_t)n), "l"(magic));
    return n - (uint32_t)hi * d;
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

extern "C" __constant__ uint32_t g_target[8];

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

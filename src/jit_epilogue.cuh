// Hash and search kernel appended after the unrolled period rounds.

struct DashHit
{
    unsigned found;
    unsigned pad;
    unsigned long long nonce;
    unsigned mix[8];
    unsigned final_hash[8];
};

__device__ __forceinline__ void dash_hash(const uint32_t* __restrict__ dag, uint32_t num_items,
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

extern "C" __global__ void __launch_bounds__(256, 2) burn_kernel_period(const uint32_t* dag,
    uint32_t num_items, uint32_t h0, uint32_t h1, uint32_t h2, uint32_t h3, uint32_t h4, uint32_t h5,
    uint32_t h6, uint32_t h7, uint64_t nonce_base, uint32_t iters, uint32_t* sink, uint32_t* final_out,
    uint32_t* mix_out, DashHit* hit)
{
    __shared__ uint32_t s_l1[4096];
    for (int i = threadIdx.x; i < 4096; i += blockDim.x)
        s_l1[i] = dag[i];
    __syncthreads();

    DashHeader hdr;
    hdr.w[0] = h0;
    hdr.w[1] = h1;
    hdr.w[2] = h2;
    hdr.w[3] = h3;
    hdr.w[4] = h4;
    hdr.w[5] = h5;
    hdr.w[6] = h6;
    hdr.w[7] = h7;

    const int lane = (int)(threadIdx.x & 15);
    const int slot = (int)(threadIdx.x >> 4);
    const int slots = (int)(blockDim.x >> 4);
    const uint64_t stride = (uint64_t)gridDim.x * (uint64_t)slots;
    uint64_t n = (uint64_t)blockIdx.x * (uint64_t)slots + (uint64_t)slot;
    uint32_t acc = 0;
#pragma unroll 1
    for (uint32_t it = 0; it < iters; ++it, n += stride)
        dash_hash(dag, num_items, s_l1, hdr, nonce_base + n, final_out, mix_out, lane == 0 ? &acc : nullptr,
            hit);
    if (lane == 0 && sink)
        sink[(uint64_t)blockIdx.x * (uint64_t)slots + (uint64_t)slot] = acc;
}

#pragma once

#include <cuda_runtime.h>

#include <cstdint>
#include <string>

// Fast KawPow kernel for one period. The miner keeps hashing on the interpreter
// until this program has been compiled and checked.

struct PeriodLaunch
{
    const uint32_t* dag = nullptr;
    uint32_t num_items = 0;
    uint32_t header[8]{};
    uint64_t nonce_base = 0;
    uint32_t iters = 0;
    uint32_t* sink = nullptr;
    uint32_t* final_out = nullptr;
    uint32_t* mix_out = nullptr;
    void* hit = nullptr;
    int grid = 1;
    cudaStream_t stream = nullptr;
};

class PeriodProgram
{
public:
    PeriodProgram(int major, int minor);
    ~PeriodProgram();

    PeriodProgram(const PeriodProgram&) = delete;
    PeriodProgram& operator=(const PeriodProgram&) = delete;

    void want(uint64_t period, bool urgent);
    bool prepare(uint64_t period, const uint32_t target[8]);
    bool live() const;
    uint64_t period() const;
    void set_target(const uint32_t target[8]);
    void unload();
    void reject_current();
    cudaError_t launch(const PeriodLaunch& job);
    std::string pull_note();

private:
    struct Impl;
    Impl* impl_;
};

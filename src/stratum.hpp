#pragma once

#include <cstdint>
#include <string>

// Live KawPow job from a stratum pool. The wallet address stays in memory
// for the login and is not written to logs.

struct PoolWork {
    std::string job_id;
    int height = 0;
    int epoch = 0;
    uint64_t period = 0;
    uint32_t header[8]{};
    uint32_t target[8]{};
    uint64_t generation = 0;
    int seed_field = 0;
};

enum class ShareKind { Accepted, Rejected, Stale };

struct ShareNote {
    ShareKind kind = ShareKind::Rejected;
    std::string text;
};

class PoolSession {
public:
    PoolSession();
    ~PoolSession();
    PoolSession(const PoolSession&) = delete;
    PoolSession& operator=(const PoolSession&) = delete;

    bool open(std::string& error);
    void close();
    bool wait_work(PoolWork& out, int timeout_ms, std::string& error);
    bool latest(PoolWork& out) const;
    bool connected() const;
    void submit(const std::string& job_id, uint64_t nonce, const uint32_t header[8], const uint32_t mix[8]);
    bool take_note(ShareNote& note);
    void counts(int& accepted, int& rejected, int& stale) const;
    bool nonce_prefix() const;
    uint64_t decorate(uint64_t counter) const;
    void local_note(ShareKind kind, const char* text);
    std::string worker() const;
    int fee_bps() const;

private:
    struct Impl;
    Impl* impl_;
};

// Coin field from the wallet file, or empty when that field is absent.
std::string wallet_coin();

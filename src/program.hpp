#pragma once

#include "ops.hpp"

#include <cstdint>
#include <iosfwd>

// Replay the KawPow period RNG. The sequence is fixed for block_number / 3
// and does not depend on the nonce. Must match cpp-kawpow mix_rng_state.
void build_kawpow_program(uint64_t block_number, RoundOps out[64]);

void emit_search_rounds(std::ostream& os, const RoundOps rounds[64], uint64_t block_number);

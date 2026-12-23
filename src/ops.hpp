#pragma once

#include <stdint.h>

// Plain period-program record shared by the host generator and the device interpreter.
// Layout is fixed: 11 cache ops, 18 math ops, 4 DAG ops. Do not add fields.

struct CacheOp
{
    uint32_t src;
    uint32_t dst;
    uint32_t sel;
};

struct MathOp
{
    uint32_t src1;
    uint32_t src2;
    uint32_t dst;
    uint32_t sel1;
    uint32_t sel2;
};

struct DagOp
{
    uint32_t dst;
    uint32_t sel;
};

struct RoundOps
{
    CacheOp cache[11];
    MathOp math[18];
    DagOp dag[4];
};

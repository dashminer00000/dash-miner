#include "program.hpp"

#include <cstdlib>
#include <fstream>
#include <iostream>
#include <string>

int main(int argc, char** argv)
{
    const uint64_t block = argc > 1 ? std::strtoull(argv[1], nullptr, 10) : 1920000ull;
    const std::string path = argc > 2 ? argv[2] : "build/search_rounds.cuh";

    RoundOps rounds[64];
    build_kawpow_program(block, rounds);

    std::ofstream out(path, std::ios::binary);
    if (!out)
    {
        std::cerr << "cannot write " << path << "\n";
        return 1;
    }
    emit_search_rounds(out, rounds, block);
    std::cout << "wrote period for block " << block << " -> " << path << "\n";
    return 0;
}

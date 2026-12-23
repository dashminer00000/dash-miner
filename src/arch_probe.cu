// Tiny compile probe. build.bat uses it to see which CUDA architectures this toolkit accepts.

extern "C" __global__ void dash_arch_probe() {}

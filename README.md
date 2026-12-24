# Dash Miner

Windows NVIDIA KawPow miner. Pool mining covers Neurai (XNA), Ravencoin (RVN), Quai (QUAI), and Field (FLD). Those coins use the same KawPow job. Any other algorithm stops with an error before GPU work starts. Pearl is recognized and does not submit a share until a Pearl reference hash matches.

AMD, macOS, and non-KawPow algorithms are not supported.

## Build

Visual Studio 2022 Build Tools and the CUDA 13.5 toolkit are required. From this directory run `build.bat`.

The script writes `build\dashminer.exe`. It compiles sm_75, sm_86, sm_89, sm_90, and sm_120, and it reports each architecture that is missing.

## Run

Copy `wallet.example.json` to `site\data\wallet.json`. Create `site\data` if it is not there.

Set `address` to the Neurai address that should be credited. Set `worker` to 1–64 characters from `A-Z`, `a-z`, `0-9`, `_`, and `-`.

`RUN-DASH.bat` starts pool mining and starts the process again if it exits. The console keeps a live lap line. Every 60 seconds it prints the average hash rate, average kernel time, and GPU temperature.

## Fee

The public fee is 0.25% (25 basis points). That is 1 submitted share in every 400.

That share is submitted for the recipient stored in the program. `feeAddress` and `feeBps` in the wallet file do not change the recipient or the rate. The repository does not contain that recipient as a readable address, and the log does not print it.

If the pool rejects the fee login, the miner stops.

## Measured run

On one RTX 5060 at a 150 W limit, the current kernel held about 22.5 MH/s across two minutes. Kernel time was about 340 ms and the GPU was about 78 C. The register file is 64 registers per thread, with no local memory. The previous kernel on that card held about 21.2 MH/s for a short run and about 19.5 MH/s for many hours, with 305 accepted shares, 0 rejected, and 2 stale.

## Third-party code

`ref/` is the Apache-2.0 cpp-kawpow library used to check hashes on the CPU. Its license is `ref/LICENSE`. Keep that notice with those files.

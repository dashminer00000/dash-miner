# Dash Miner

Windows NVIDIA KawPow miner for Neurai (XNA). Ravencoin (RVN) can be selected at runtime when a block height is given. Any other algorithm stops with an error before GPU work starts.

AMD, macOS, and non-KawPow algorithms are not supported.

## Build

Visual Studio 2022 Build Tools and the CUDA 13.5 toolkit are required. From this directory run `build.bat`.

The script writes `build\dashminer.exe`. It compiles sm_75, sm_86, sm_89, sm_90, and sm_120, and it reports each architecture that is missing.

## Run

Copy `site\data\wallet.example.json` to `site\data\wallet.json`.

Set `address` to the Neurai address that should be credited. Set `worker` to 1–64 characters from `A-Z`, `a-z`, `0-9`, `_`, and `-`.

`RUN-DASH.bat` starts pool mining and starts the process again if it exits. The console keeps a live lap line. Every 60 seconds it prints the average hash rate, average kernel time, and GPU temperature.

## Fee

The public fee is 0.25% (25 basis points). That is 1 submitted share in every 400.

The miner submits that share for `feeAddress.worker` only when `feeAddress` is a valid token. `feeBps` 0 disables the fee and does not send a second login. If `feeBps` is omitted, the miner uses 25. If `feeBps` is above 0 and `feeAddress` is missing or not a valid token, the miner stops with `fee address is missing`.

This repository does not contain a payout address. No address is compiled into the program.

If the pool rejects the fee login, mining continues and later shares stay on the mining address.

## Site

`START-DASH-SITE.bat` serves http://127.0.0.1:18791 and binds to 127.0.0.1 only. The page reads `site\data\wallet.json` on that machine. Do not publish that file.

## Measured run

On one RTX 5060, a pool session held about 20 MH/s across 8 minutes. Kernel time was about 365 ms and the GPU was about 79 C. The pool accepted 6 shares, with 0 rejected and 0 stale.

## Third-party code

`ref/` is the Apache-2.0 cpp-kawpow library used to check hashes on the CPU. Its license is `ref/LICENSE`. Keep that notice with those files.

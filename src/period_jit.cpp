#include "period_jit.hpp"

#include "program.hpp"

#include <cuda.h>
#include <nvrtc.h>

#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>

#include <chrono>
#include <cstdlib>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <deque>
#include <mutex>
#include <set>
#include <sstream>
#include <string>
#include <thread>
#include <utility>
#include <vector>

namespace
{
std::string narrow(const std::wstring& text)
{
    std::string out;
    out.reserve(text.size());
    for (wchar_t c : text)
        out.push_back(c > 0 && c < 128 ? static_cast<char>(c) : '?');
    return out;
}

std::string exe_dir()
{
    wchar_t buf[MAX_PATH];
    const DWORD n = GetModuleFileNameW(nullptr, buf, MAX_PATH);
    std::wstring path(buf, buf + (n > 0 ? n : 0));
    const auto slash = path.find_last_of(L"\\/");
    if (slash != std::wstring::npos)
        path.resize(slash);
    return narrow(path);
}

std::string read_text(const std::string& path)
{
    FILE* file = std::fopen(path.c_str(), "rb");
    if (!file)
        return {};
    std::string text;
    char buf[4096];
    size_t n = 0;
    while ((n = std::fread(buf, 1, sizeof(buf), file)) > 0)
        text.append(buf, buf + n);
    std::fclose(file);
    return text;
}

std::string find_source(const char* name)
{
    const std::string rel = std::string("src\\") + name;
    if (!read_text(rel).empty())
        return rel;
    const std::string beside = exe_dir() + "\\..\\src\\" + name;
    if (!read_text(beside).empty())
        return beside;
    return {};
}

void append_log(const std::string& line)
{
    CreateDirectoryA("build", nullptr);
    if (FILE* file = std::fopen("build\\jit.log", "a"))
    {
        std::fputs(line.c_str(), file);
        std::fputc('\n', file);
        std::fclose(file);
    }
}

std::string cache_path(uint64_t period, int major, int minor)
{
    char name[96];
    std::snprintf(name, sizeof(name), "build\\periods\\%llu-sm%d%d-v3.cubin",
        static_cast<unsigned long long>(period), major, minor);
    return name;
}

std::vector<char> read_bin(const std::string& path)
{
    FILE* file = std::fopen(path.c_str(), "rb");
    if (!file)
        return {};
    std::vector<char> bytes;
    char buf[8192];
    size_t n = 0;
    while ((n = std::fread(buf, 1, sizeof(buf), file)) > 0)
        bytes.insert(bytes.end(), buf, buf + n);
    std::fclose(file);
    if (bytes.size() < 64)
        bytes.clear();
    return bytes;
}

bool write_bin(const std::string& path, const std::vector<char>& bytes)
{
    CreateDirectoryA("build", nullptr);
    CreateDirectoryA("build\\periods", nullptr);
    const std::string tmp = path + ".tmp";
    FILE* file = std::fopen(tmp.c_str(), "wb");
    if (!file)
        return false;
    const bool ok = std::fwrite(bytes.data(), 1, bytes.size(), file) == bytes.size();
    std::fclose(file);
    if (!ok)
    {
        DeleteFileA(tmp.c_str());
        return false;
    }
    DeleteFileA(path.c_str());
    if (!MoveFileA(tmp.c_str(), path.c_str()))
    {
        DeleteFileA(tmp.c_str());
        return false;
    }
    return true;
}

struct Nvrtc
{
    HMODULE module = nullptr;
    std::string include;
    nvrtcResult (*create)(nvrtcProgram*, const char*, const char*, int, const char* const*, const char* const*) =
        nullptr;
    nvrtcResult (*destroy)(nvrtcProgram*) = nullptr;
    nvrtcResult (*compile)(nvrtcProgram, int, const char* const*) = nullptr;
    nvrtcResult (*log_size)(nvrtcProgram, size_t*) = nullptr;
    nvrtcResult (*log)(nvrtcProgram, char*) = nullptr;
    nvrtcResult (*cubin_size)(nvrtcProgram, size_t*) = nullptr;
    nvrtcResult (*cubin)(nvrtcProgram, char*) = nullptr;
    const char* (*error)(nvrtcResult) = nullptr;
};

Nvrtc& nvrtc_api()
{
    static Nvrtc api;
    static bool ready = false;
    if (ready)
        return api;
    ready = true;

    std::vector<std::wstring> dirs;
    wchar_t env[1024];
    const DWORD got = GetEnvironmentVariableW(L"CUDA_PATH", env, 1024);
    if (got > 0 && got < 1024)
        dirs.push_back(std::wstring(env) + L"\\bin\\x64");
    dirs.push_back(L"C:\\Program Files\\NVIDIA GPU Computing Toolkit\\CUDA\\v13.5\\bin\\x64");

    for (const std::wstring& dir : dirs)
    {
        WIN32_FIND_DATAW found{};
        const HANDLE handle = FindFirstFileW((dir + L"\\nvrtc64_*.dll").c_str(), &found);
        if (handle == INVALID_HANDLE_VALUE)
            continue;
        const std::wstring full = dir + L"\\" + found.cFileName;
        FindClose(handle);
        HMODULE module = LoadLibraryExW(full.c_str(), nullptr, LOAD_WITH_ALTERED_SEARCH_PATH);
        if (!module)
            continue;
        api.module = module;
        auto need = [&](const char* name) -> FARPROC {
            return GetProcAddress(module, name);
        };
        api.create = reinterpret_cast<decltype(api.create)>(need("nvrtcCreateProgram"));
        api.destroy = reinterpret_cast<decltype(api.destroy)>(need("nvrtcDestroyProgram"));
        api.compile = reinterpret_cast<decltype(api.compile)>(need("nvrtcCompileProgram"));
        api.log_size = reinterpret_cast<decltype(api.log_size)>(need("nvrtcGetProgramLogSize"));
        api.log = reinterpret_cast<decltype(api.log)>(need("nvrtcGetProgramLog"));
        api.cubin_size = reinterpret_cast<decltype(api.cubin_size)>(need("nvrtcGetCUBINSize"));
        api.cubin = reinterpret_cast<decltype(api.cubin)>(need("nvrtcGetCUBIN"));
        api.error = reinterpret_cast<decltype(api.error)>(need("nvrtcGetErrorString"));
        const auto slash = dir.rfind(L"\\bin\\x64");
        if (slash != std::wstring::npos)
            api.include = narrow(dir.substr(0, slash) + L"\\include");
        if (!api.create || !api.destroy || !api.compile || !api.log_size || !api.log || !api.cubin_size || !api.cubin)
        {
            FreeLibrary(module);
            api = Nvrtc{};
            continue;
        }
        break;
    }
    return api;
}

bool compile_period_cubin(uint64_t period, int major, int minor, std::vector<char>& cubin, std::string& error)
{
    cubin.clear();
    const std::string cached = cache_path(period, major, minor);
    cubin = read_bin(cached);
    if (!cubin.empty())
    {
        error = "cache";
        return true;
    }

    Nvrtc& api = nvrtc_api();
    if (!api.module)
    {
        error = "program compiler unavailable";
        return false;
    }

    const std::string keccak = find_source("keccak_dev.cuh");
    const std::string prelude = find_source("jit_prelude.cuh");
    const std::string epilogue = find_source("jit_epilogue.cuh");
    if (keccak.empty() || prelude.empty() || epilogue.empty())
    {
        error = "program source missing";
        return false;
    }

    RoundOps rounds[64];
    build_kawpow_program(period * 3u, rounds);
    std::ostringstream emitted;
    emit_search_rounds(emitted, rounds, period * 3u);

    std::string source;
    source.reserve(400000);
    source += "typedef unsigned int uint32_t;\n";
    source += "typedef unsigned long long uint64_t;\n";
    std::string keccak_text = read_text(keccak);
    const std::string stdint_inc = "#include <stdint.h>";
    const auto stdint_at = keccak_text.find(stdint_inc);
    if (stdint_at != std::string::npos)
        keccak_text.erase(stdint_at, stdint_inc.size());
    source += keccak_text;
    source += "\n";
    source += read_text(prelude);
    source += "\n";
    source += emitted.str();
    source += "\n";
    source += read_text(epilogue);

    nvrtcProgram prog{};
    nvrtcResult result = api.create(&prog, source.c_str(), "period.cu", 0, nullptr, nullptr);
    if (result != NVRTC_SUCCESS)
    {
        error = api.error ? api.error(result) : "nvrtc create failed";
        return false;
    }

    std::vector<std::string> opt_store;
    opt_store.push_back("-arch=sm_" + std::to_string(major) + std::to_string(minor));
    if (!api.include.empty())
        opt_store.push_back("--include-path=" + api.include);
    opt_store.push_back("--std=c++17");
    std::vector<const char*> opts;
    opts.reserve(opt_store.size());
    for (const std::string& opt : opt_store)
        opts.push_back(opt.c_str());

    const auto t0 = std::chrono::steady_clock::now();
    result = api.compile(prog, static_cast<int>(opts.size()), opts.data());
    const double seconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();

    size_t log_bytes = 0;
    api.log_size(prog, &log_bytes);
    std::string log(log_bytes ? log_bytes : 1, '\0');
    if (log_bytes)
        api.log(prog, log.data());

    if (result != NVRTC_SUCCESS)
    {
        append_log("period " + std::to_string(period) + " fail " + opt_store[0]);
        append_log(log);
        api.destroy(&prog);
        error = "program compile failed";
        return false;
    }

    size_t bytes = 0;
    result = api.cubin_size(prog, &bytes);
    if (result != NVRTC_SUCCESS || bytes < 64)
    {
        api.destroy(&prog);
        error = "program compile failed";
        return false;
    }
    cubin.resize(bytes);
    result = api.cubin(prog, cubin.data());
    api.destroy(&prog);
    if (result != NVRTC_SUCCESS)
    {
        cubin.clear();
        error = "program compile failed";
        return false;
    }
    write_bin(cached, cubin);
    char line[160];
    std::snprintf(line, sizeof(line), "period %llu ok %zu bytes %.1f s %s",
        static_cast<unsigned long long>(period), cubin.size(), seconds, opt_store[0].c_str());
    append_log(line);
    error = "compiled";
    return true;
}

const char* driver_text(CUresult result)
{
    const char* text = nullptr;
    if (cuGetErrorString(result, &text) == CUDA_SUCCESS && text)
        return text;
    return "driver error";
}
} // namespace

struct PeriodProgram::Impl
{
    int major = 0;
    int minor = 0;
    std::mutex mu;
    std::condition_variable cv;
    bool stop = false;
    bool compiling = false;
    uint64_t compiling_period = 0;
    std::deque<uint64_t> queue;
    std::vector<std::pair<uint64_t, std::vector<char>>> ready;
    std::set<uint64_t> rejected;
    std::string note;
    std::thread worker;

    CUmodule module = nullptr;
    CUfunction function = nullptr;
    CUdeviceptr target_ptr = 0;
    bool driver = false;
    bool live = false;
    uint64_t loaded = 0;
    uint32_t last_target[8]{};
    bool have_target = false;

    void run()
    {
        SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_BELOW_NORMAL);
        for (;;)
        {
            uint64_t period = 0;
            {
                std::unique_lock<std::mutex> lock(mu);
                cv.wait(lock, [&] { return stop || !queue.empty(); });
                if (stop && queue.empty())
                    return;
                if (queue.empty())
                    continue;
                period = queue.front();
                queue.pop_front();
                compiling = true;
                compiling_period = period;
            }

            std::vector<char> cubin;
            std::string error;
            const bool ok = compile_period_cubin(period, major, minor, cubin, error);
            {
                std::lock_guard<std::mutex> lock(mu);
                compiling = false;
                compiling_period = 0;
                if (stop)
                    return;
                if (!ok)
                {
                    rejected.insert(period);
                    note = error.empty() ? "program compile failed" : error;
                }
                else if (!rejected.count(period))
                {
                    ready.emplace_back(period, std::move(cubin));
                    while (ready.size() > 3)
                        ready.erase(ready.begin());
                }
            }
        }
    }
};

PeriodProgram::PeriodProgram(int major, int minor) : impl_(new Impl)
{
    impl_->major = major;
    impl_->minor = minor;
    impl_->worker = std::thread([this] { impl_->run(); });
}

PeriodProgram::~PeriodProgram()
{
    {
        std::lock_guard<std::mutex> lock(impl_->mu);
        impl_->stop = true;
    }
    impl_->cv.notify_all();
    if (impl_->worker.joinable())
        impl_->worker.join();
    unload();
    delete impl_;
    impl_ = nullptr;
}

void PeriodProgram::want(uint64_t period, bool urgent)
{
    if (!period)
        return;
    {
        std::lock_guard<std::mutex> lock(impl_->mu);
        if (impl_->rejected.count(period))
            return;
        if (impl_->compiling && impl_->compiling_period == period)
            return;
        for (const auto& item : impl_->ready)
        {
            if (item.first == period)
                return;
        }
        for (auto it = impl_->queue.begin(); it != impl_->queue.end(); ++it)
        {
            if (*it != period)
                continue;
            if (urgent && it != impl_->queue.begin())
            {
                impl_->queue.erase(it);
                impl_->queue.push_front(period);
            }
            return;
        }
        if (urgent)
            impl_->queue.push_front(period);
        else
            impl_->queue.push_back(period);
    }
    impl_->cv.notify_one();
}

bool PeriodProgram::prepare(uint64_t period, const uint32_t target[8])
{
    if (impl_->live && impl_->loaded == period)
    {
        set_target(target);
        return false;
    }

    std::vector<char> cubin;
    {
        std::lock_guard<std::mutex> lock(impl_->mu);
        for (auto it = impl_->ready.begin(); it != impl_->ready.end(); ++it)
        {
            if (it->first != period)
                continue;
            cubin = std::move(it->second);
            impl_->ready.erase(it);
            break;
        }
    }
    if (cubin.empty())
        return false;

    unload();
    if (!impl_->driver)
    {
        if (cuInit(0) != CUDA_SUCCESS)
        {
            std::lock_guard<std::mutex> lock(impl_->mu);
            impl_->rejected.insert(period);
            impl_->note = "program compile failed";
            return false;
        }
        impl_->driver = true;
    }

    CUresult result = cuModuleLoadData(&impl_->module, cubin.data());
    if (result != CUDA_SUCCESS)
    {
        append_log(std::string("load ") + driver_text(result));
        impl_->module = nullptr;
        std::lock_guard<std::mutex> lock(impl_->mu);
        impl_->rejected.insert(period);
        impl_->note = "program compile failed";
        DeleteFileA(cache_path(period, impl_->major, impl_->minor).c_str());
        return false;
    }
    result = cuModuleGetFunction(&impl_->function, impl_->module, "burn_kernel_period");
    if (result == CUDA_SUCCESS)
        cuFuncSetAttribute(impl_->function, CU_FUNC_ATTRIBUTE_PREFERRED_SHARED_MEMORY_CARVEOUT, 100);
    size_t bytes = 0;
    const CUresult global = cuModuleGetGlobal(&impl_->target_ptr, &bytes, impl_->module, "g_target");
    if (result != CUDA_SUCCESS || global != CUDA_SUCCESS || bytes < 32)
    {
        append_log("period kernel symbols missing");
        unload();
        std::lock_guard<std::mutex> lock(impl_->mu);
        impl_->rejected.insert(period);
        impl_->note = "program compile failed";
        DeleteFileA(cache_path(period, impl_->major, impl_->minor).c_str());
        return false;
    }
    impl_->live = true;
    impl_->loaded = period;
    impl_->have_target = false;
    set_target(target);
    return true;
}

bool PeriodProgram::live() const
{
    return impl_->live;
}

uint64_t PeriodProgram::period() const
{
    return impl_->loaded;
}

void PeriodProgram::set_target(const uint32_t target[8])
{
    if (!impl_->target_ptr || !target)
        return;
    if (impl_->have_target && std::memcmp(impl_->last_target, target, 32) == 0)
        return;
    if (cuMemcpyHtoD(impl_->target_ptr, target, 32) != CUDA_SUCCESS)
        return;
    std::memcpy(impl_->last_target, target, 32);
    impl_->have_target = true;
}

void PeriodProgram::unload()
{
    if (impl_->module)
        cuModuleUnload(impl_->module);
    impl_->module = nullptr;
    impl_->function = nullptr;
    impl_->target_ptr = 0;
    impl_->live = false;
    impl_->loaded = 0;
    impl_->have_target = false;
}

void PeriodProgram::reject_current()
{
    const uint64_t period = impl_->loaded;
    const int major = impl_->major;
    const int minor = impl_->minor;
    unload();
    if (!period)
        return;
    DeleteFileA(cache_path(period, major, minor).c_str());
    std::lock_guard<std::mutex> lock(impl_->mu);
    impl_->rejected.insert(period);
}

cudaError_t PeriodProgram::launch(const PeriodLaunch& job)
{
    if (!impl_->function)
        return cudaErrorInvalidDeviceFunction;
    const uint32_t* dag = job.dag;
    uint32_t num_items = job.num_items;
    uint32_t h0 = job.header[0];
    uint32_t h1 = job.header[1];
    uint32_t h2 = job.header[2];
    uint32_t h3 = job.header[3];
    uint32_t h4 = job.header[4];
    uint32_t h5 = job.header[5];
    uint32_t h6 = job.header[6];
    uint32_t h7 = job.header[7];
    uint64_t nonce_base = job.nonce_base;
    uint32_t iters = job.iters;
    uint32_t* sink = job.sink;
    uint32_t* final_out = job.final_out;
    uint32_t* mix_out = job.mix_out;
    void* hit = job.hit;
    void* args[] = {&dag, &num_items, &h0, &h1, &h2, &h3, &h4, &h5, &h6, &h7, &nonce_base, &iters, &sink,
        &final_out, &mix_out, &hit};
    const unsigned grid = job.grid > 0 ? static_cast<unsigned>(job.grid) : 1u;
    const CUresult result = cuLaunchKernel(impl_->function, grid, 1, 1, 256, 1, 1, 0,
        reinterpret_cast<CUstream>(job.stream), args, nullptr);
    if (result != CUDA_SUCCESS)
    {
        append_log(std::string("launch ") + driver_text(result));
        return cudaErrorLaunchFailure;
    }
    return cudaSuccess;
}

std::string PeriodProgram::pull_note()
{
    std::lock_guard<std::mutex> lock(impl_->mu);
    std::string note;
    note.swap(impl_->note);
    return note;
}

#ifdef PERIOD_JIT_MAIN
int main(int argc, char** argv)
{
    unsigned long long period = 640947;
    if (argc > 1)
        period = std::strtoull(argv[1], nullptr, 10);
    std::vector<char> cubin;
    std::string error;
    const auto t0 = std::chrono::steady_clock::now();
    const bool ok = compile_period_cubin(period, 12, 0, cubin, error);
    const double seconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
    std::printf("%s period %llu bytes %zu sec %.1f %s\n", ok ? "OK" : "FAIL", period, cubin.size(), seconds,
        error.c_str());
    if (!ok || argc < 3 || argv[2][0] != 'l')
        return ok ? 0 : 1;
    if (cuInit(0) != CUDA_SUCCESS)
    {
        std::printf("FAIL cuInit\n");
        return 1;
    }
    CUdevice device = 0;
    CUcontext context = nullptr;
    if (cuDeviceGet(&device, 0) != CUDA_SUCCESS || cuDevicePrimaryCtxRetain(&context, device) != CUDA_SUCCESS ||
        cuCtxSetCurrent(context) != CUDA_SUCCESS)
    {
        std::printf("FAIL context\n");
        return 1;
    }
    CUmodule module = nullptr;
    CUfunction function = nullptr;
    CUdeviceptr target = 0;
    size_t bytes = 0;
    const CUresult loaded = cuModuleLoadData(&module, cubin.data());
    const CUresult fn = loaded == CUDA_SUCCESS ? cuModuleGetFunction(&function, module, "burn_kernel_period")
                                               : CUDA_ERROR_INVALID_HANDLE;
    const CUresult global =
        loaded == CUDA_SUCCESS ? cuModuleGetGlobal(&target, &bytes, module, "g_target") : CUDA_ERROR_INVALID_HANDLE;
    std::printf("load %d fn %d global %d bytes %zu\n", (int)loaded, (int)fn, (int)global, bytes);
    if (module)
        cuModuleUnload(module);
    cuDevicePrimaryCtxRelease(device);
    return loaded == CUDA_SUCCESS && fn == CUDA_SUCCESS && global == CUDA_SUCCESS && bytes >= 32 ? 0 : 1;
}
#endif

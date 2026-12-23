#pragma once

// Console layout for Dash Miner. Words stay technical.
// Color is a no-op when the console cannot do VT sequences.

#include <cstdio>
#include <string>

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#endif

namespace deck
{
inline bool g_color = false;

inline void enable()
{
#ifdef _WIN32
    SetConsoleTitleW(L"Dash Miner");
    SetConsoleOutputCP(65001);
    HANDLE out = GetStdHandle(STD_OUTPUT_HANDLE);
    DWORD mode = 0;
    if (out != INVALID_HANDLE_VALUE && GetConsoleMode(out, &mode))
    {
        mode |= 0x0004; // ENABLE_VIRTUAL_TERMINAL_PROCESSING
        g_color = SetConsoleMode(out, mode) != 0;
    }
    HANDLE in = GetStdHandle(STD_INPUT_HANDLE);
    DWORD in_mode = 0;
    if (in != INVALID_HANDLE_VALUE && GetConsoleMode(in, &in_mode))
    {
        // Quick-edit pauses the process on a click and looks like a crash.
        in_mode |= 0x0080; // ENABLE_EXTENDED_FLAGS
        in_mode &= ~static_cast<DWORD>(0x0040); // ENABLE_QUICK_EDIT_MODE
        SetConsoleMode(in, in_mode);
    }
#endif
}

inline void home()
{
    std::fputs(g_color ? "\x1b[H" : "\n", stdout);
}

inline void hide_cursor()
{
    std::fputs(g_color ? "\x1b[?25l" : "", stdout);
}

inline const char* paint(const char* code)
{
    return g_color ? code : "";
}

inline const char* reset()
{
    return paint("\x1b[0m");
}

inline void banner()
{
    std::fputs(paint("\x1b[38;5;159m"), stdout);
    std::fputs("     DASH MINER\n", stdout);
    std::fputs(paint("\x1b[38;5;67m"), stdout);
    std::fputs("     KawPow\n", stdout);
    std::fputs(reset(), stdout);
}

inline void rule()
{
    std::fputs(paint("\x1b[38;5;60m"), stdout);
    std::fputs("     ---------------------------------------------\n", stdout);
    std::fputs(reset(), stdout);
}

inline void line(const char* label, const std::string& value, const char* value_color = "\x1b[38;5;195m")
{
    std::fprintf(stdout, "     %s%-12s%s %s%s%s\n", paint("\x1b[38;5;110m"), label, reset(),
        paint(value_color), value.c_str(), reset());
}

inline void note(const std::string& text)
{
    std::fprintf(stdout, "     %s%s%s\n", paint("\x1b[38;5;67m"), text.c_str(), reset());
}

inline void fail(const char* what, const char* detail)
{
    std::fprintf(stdout, "     %serror%s    %s\n     %s\n", paint("\x1b[38;5;203m"), reset(), what,
        detail ? detail : "");
}

inline void belt(int pct)
{
    if (pct < 0)
        pct = 0;
    if (pct > 100)
        pct = 100;
    char bar[22];
    int filled = pct / 5;
    for (int i = 0; i < 20; ++i)
        bar[i] = i < filled ? '#' : '.';
    bar[20] = 0;
    std::fprintf(stdout, "\r     %sdataset%s    [%s%s%s] %3d%%", paint("\x1b[38;5;110m"), reset(),
        paint("\x1b[38;5;87m"), bar, reset(), pct);
    std::fflush(stdout);
}
} // namespace deck

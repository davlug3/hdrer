#include "hdrer/crash.h"
#include <atomic>
#include <csignal>
#include <cstring>
#include <ctime>
#if defined(__ANDROID__)
#include <unwind.h>
#include <dlfcn.h>
#else
#include <execinfo.h>
#endif
#include <fcntl.h>
#include <unistd.h>

namespace {
std::atomic<int> g_fd{-1};
std::atomic<int> g_installed{0};
alignas(16) unsigned char g_altstack[64 * 1024];
struct sigaction g_previous[3]{};
constexpr int kSignals[3] = {SIGSEGV, SIGABRT, SIGBUS};

void write_all(int fd, const char* text, size_t n) {
    while (n > 0) {
        const ssize_t w = ::write(fd, text, n);
        if (w <= 0) return;
        text += w;
        n -= size_t(w);
    }
}
void write_str(int fd, const char* text) { write_all(fd, text, std::strlen(text)); }
void write_num(int fd, long long v) {
    char buf[24];
    int i = 24;
    bool neg = v < 0;
    unsigned long long u = neg ? (unsigned long long)(-(v + 1)) + 1 : (unsigned long long)(v);
    do { buf[--i] = char('0' + (u % 10)); u /= 10; } while (u);
    if (neg) buf[--i] = '-';
    write_all(fd, buf + i, size_t(24 - i));
}

void crash_handler(int sig, siginfo_t* info, void*) {
    const int fd = g_fd.load(std::memory_order_relaxed);
    if (fd >= 0) {
        char stamp[32]{};
        const std::time_t now = std::time(nullptr);
        std::tm tmv{};
        gmtime_r(&now, &tmv);
        // "YYYY-MM-DDTHH:MM:SSZ [native-crash] signal=N addr=0x...\\n"
        auto two = [&](char* p, int v) { *p++ = char('0' + (v / 10) % 10); *p++ = char('0' + v % 10); return p; };
        char* p = stamp;
        auto num4 = [&](int v) {
            *p++ = char('0' + (v / 1000) % 10); *p++ = char('0' + (v / 100) % 10);
            *p++ = char('0' + (v / 10) % 10); *p++ = char('0' + v % 10);
        };
        num4(tmv.tm_year + 1900); *p++ = '-'; p = two(p, tmv.tm_mon + 1); *p++ = '-';
        p = two(p, tmv.tm_mday); *p++ = 'T'; p = two(p, tmv.tm_hour); *p++ = ':';
        p = two(p, tmv.tm_min); *p++ = ':'; p = two(p, tmv.tm_sec); *p++ = 'Z';
        *p = 0;
        write_str(fd, stamp);
        write_str(fd, " [native-crash] signal=");
        write_num(fd, sig);
        write_str(fd, " addr=0x");
        write_num(fd, (long long)(uintptr_t)(info ? info->si_addr : nullptr));
        write_str(fd, "\n");
#if defined(__ANDROID__)
        struct FrameCtx { void* frames[64]; int count = 0; };
        FrameCtx ctx{};
        _Unwind_Backtrace([](_Unwind_Context* uc, void* arg) -> _Unwind_Reason_Code {
            auto* c = static_cast<FrameCtx*>(arg);
            if (c->count < 64) c->frames[c->count++] = reinterpret_cast<void*>(_Unwind_GetIP(uc));
            return _URC_NO_REASON;
        }, &ctx);
        for (int i = 0; i < ctx.count; ++i) {
            Dl_info info{};
            write_str(fd, "  #");
            write_num(fd, i);
            if (dladdr(ctx.frames[i], &info) && info.dli_sname) {
                write_str(fd, " ");
                write_str(fd, info.dli_sname);
            }
            write_str(fd, "\n");
        }
#else
        void* frames[64];
        const int count = backtrace(frames, 64);
        if (count > 0) backtrace_symbols_fd(frames, count, fd);
#endif
    }
    for (int i = 0; i < 3; ++i) {
        if (kSignals[i] == sig) {
            sigaction(sig, &g_previous[i], nullptr);
            break;
        }
    }
    std::raise(sig);
    _exit(128 + sig);
}
} // namespace

extern "C" hdrer_status hdrer_crash_install(const char* path) {
    if (!path || !*path) return HDRER_INVALID_ARGUMENT;
    if (g_installed.exchange(1)) return HDRER_OK;
    const int fd = ::open(path, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd < 0) return HDRER_NUMERIC_ERROR;
    g_fd.store(fd, std::memory_order_relaxed);
    stack_t ss{};
    ss.ss_sp = g_altstack;
    ss.ss_size = sizeof(g_altstack);
    ss.ss_flags = 0;
    sigaltstack(&ss, nullptr);
    struct sigaction action {};
    action.sa_sigaction = crash_handler;
    action.sa_flags = SA_SIGINFO | SA_ONSTACK;
    sigemptyset(&action.sa_mask);
    for (int i = 0; i < 3; ++i) {
        if (sigaction(kSignals[i], &action, &g_previous[i]) != 0) {
            g_installed.store(0);
            return HDRER_NUMERIC_ERROR;
        }
    }
    return HDRER_OK;
}

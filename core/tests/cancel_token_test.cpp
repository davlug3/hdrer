#include "hdrer/project.h"
#include <cstdio>
#include <thread>
static int failures = 0;
static void expect(bool ok, const char* what) {
    if (!ok) { std::fprintf(stderr, "FAIL: %s\n", what); ++failures; }
}
int main() {
    hdrer_cancel_token* token = hdrer_cancel_token_create();
    expect(token != nullptr, "token create");
    expect(hdrer_cancel_token_cancelled(token) == 0, "token starts uncancelled");
    expect(hdrer_cancel_token_cancelled(nullptr) == 0, "null token not cancelled");
    hdrer_cancel_token_cancel(nullptr); // must be safe
    // Pre-cancelled token short-circuits before touching the project tree.
    hdrer_cancel_token_cancel(token);
    expect(hdrer_cancel_token_cancelled(token) == 1, "token cancelled");
    expect(hdrer_project_run_v2("/nonexistent-hdrer-root", 0, nullptr, nullptr, token) == HDRER_CANCELLED,
           "pre-cancelled run returns HDRER_CANCELLED");
    hdrer_cancel_token_destroy(token);
    hdrer_cancel_token_destroy(nullptr); // must be safe
    // Fresh token: invalid root still fails as numeric error, not cancelled.
    hdrer_cancel_token* fresh = hdrer_cancel_token_create();
    expect(fresh != nullptr, "fresh token create");
    expect(hdrer_project_run_v2("/nonexistent-hdrer-root", 0, nullptr, nullptr, fresh) == HDRER_NUMERIC_ERROR,
           "uncancelled run on invalid root is numeric error");
    expect(hdrer_project_run_v2(nullptr, 0, nullptr, nullptr, fresh) == HDRER_INVALID_ARGUMENT,
           "null root invalid");
    expect(hdrer_project_run_v2("/nonexistent-hdrer-root", 99, nullptr, nullptr, fresh) == HDRER_INVALID_ARGUMENT,
           "stage out of range invalid");
    // Concurrent cancel is race-free (value only ever transitions 0 -> 1).
    std::thread t([&] { hdrer_cancel_token_cancel(fresh); });
    t.join();
    expect(hdrer_cancel_token_cancelled(fresh) == 1, "concurrent cancel visible");
    hdrer_cancel_token_destroy(fresh);
    // v1 entry point unchanged.
    expect(hdrer_project_run("/nonexistent-hdrer-root", 0, nullptr, nullptr) == HDRER_NUMERIC_ERROR,
           "v1 run unchanged");
    if (failures) return 1;
    std::printf("cancel token test passed\n");
    return 0;
}

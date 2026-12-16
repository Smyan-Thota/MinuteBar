#ifndef MINUTEBAR_ENGINE_H
#define MINUTEBAR_ENGINE_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct Engine Engine;

// All calls belong to the AppKit main thread. Free returned JSON with mb_free.
Engine *mb_open(const char *path, char **error);
// Layout matches model::ClockView in Rust.
typedef struct {
    uint64_t timer_ms;
    uint64_t duration_s;
    uint64_t watch_ms;
    size_t shortcut;
    bool timer_running;
    bool timer_finished;
    bool watch_running;
    bool show_clock;
    bool watch_started;
} MBClockView;

MBClockView mb_clocks(const Engine *engine);
char *mb_lists(const Engine *engine);
char *mb_status(const Engine *engine);
char *mb_apply(Engine *engine, const char *payload);
void mb_free(char *value);
void mb_close(Engine *engine);
int mb_run(bool smoke);
#endif

#ifndef MINUTEBAR_ENGINE_H
#define MINUTEBAR_ENGINE_H
#include <stdbool.h>

typedef struct Engine Engine;

// All calls belong to the AppKit main thread. Free returned JSON with mb_free.
Engine *mb_open(const char *path, char **error);
char *mb_snapshot(const Engine *engine, bool full);
char *mb_apply(Engine *engine, const char *payload);
void mb_free(char *value);
void mb_close(Engine *engine);
int mb_run(bool smoke);
#endif

#ifndef BELLBOARD_ENGINE_H
#define BELLBOARD_ENGINE_H
#include <stddef.h>
#include <stdint.h>

// One JSON object (UTF-8, not terminated), valid only during the call. Called on the engine's own thread, never
// on two threads at once.
typedef void (*bb_heard)(void *context, const uint8_t *json, size_t length);

// `home` is where the board is saved; NULL for the usual place. The first event is always `hello`.
// NULL comes back only when the engine's thread could not start.
void *bb_start(const char *home, bb_heard heard, void *context);

// One JSON object, copied before this returns. Never blocks.
void bb_send(void *engine, const uint8_t *json, size_t length);

// Ends every session the way closing a window does, saves, and frees the engine. `heard` is not called after it returns.
void bb_stop(void *engine);
#endif

#ifndef RUNNER_MPRIS_H_
#define RUNNER_MPRIS_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

typedef struct _MprisBridge MprisBridge;

MprisBridge* mpris_bridge_new(FlBinaryMessenger* messenger, GApplication* app);
void mpris_bridge_free(MprisBridge* bridge);

#endif  // RUNNER_MPRIS_H_

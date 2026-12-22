#ifndef RUNNER_SMTC_BRIDGE_H_
#define RUNNER_SMTC_BRIDGE_H_

#ifdef __cplusplus
extern "C" {
#endif

struct SmtcMediaInfo {
  bool valid;
  bool playing;
  char player_name[128];
  char title[256];
  char artist[256];
  char album[256];
};

// Queries active Windows SMTC session (prefers Playing over Paused, skips self).
// Intended to be called from a background MTA worker thread.
bool SmtcGetCurrentMedia(SmtcMediaInfo* out);

// Sends a transport command ("playPause", "play", "pause", "next", "previous")
// to the matching SMTC session (or active session when player_name is null/empty).
// Intended to be called from a background MTA worker thread.
bool SmtcSendCommand(const char* command, const char* player_name);

#ifdef __cplusplus
}
#endif

#endif  // RUNNER_SMTC_BRIDGE_H_

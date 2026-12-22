#include "smtc_bridge.h"

#include <windows.h>

#include <cstring>
#include <string>

#if defined(__has_include) && __has_include(<winrt/Windows.Media.Control.h>)
#define MAPRISMA_HAS_WINRT_SMTC 1
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Media.Control.h>
#include <winrt/base.h>
#else
#define MAPRISMA_HAS_WINRT_SMTC 0
#endif

namespace {

#if MAPRISMA_HAS_WINRT_SMTC

using winrt::Windows::Media::Control::
    GlobalSystemMediaTransportControlsSession;
using winrt::Windows::Media::Control::
    GlobalSystemMediaTransportControlsSessionManager;
using winrt::Windows::Media::Control::
    GlobalSystemMediaTransportControlsSessionPlaybackStatus;

void CopyHStringToUtf8(const winrt::hstring& src, char* dst, size_t dst_size) {
  if (!dst || dst_size == 0) return;
  dst[0] = '\0';
  if (src.empty()) return;
  int len = static_cast<int>(src.size());
  while (len > 0) {
    const int needed = WideCharToMultiByte(
        CP_UTF8, 0, src.c_str(), len, nullptr, 0, nullptr, nullptr);
    if (needed > 0 && static_cast<size_t>(needed) < dst_size) {
      WideCharToMultiByte(
          CP_UTF8, 0, src.c_str(), len, dst,
          static_cast<int>(dst_size - 1), nullptr, nullptr);
      dst[needed] = '\0';
      return;
    }
    // Truncate cleanly on UTF-16 codepoint boundary (never split surrogate pair).
    len = (len >= 2 && src[len - 1] >= 0xDC00 && src[len - 1] <= 0xDFFF &&
           src[len - 2] >= 0xD800 && src[len - 2] <= 0xDBFF)
              ? len - 2
              : len - 1;
  }
}

std::wstring ToLowerWide(const std::wstring& s) {
  std::wstring lower = s;
  for (auto& ch : lower) {
    if (ch >= L'A' && ch <= L'Z') {
      ch = static_cast<wchar_t>(ch - L'A' + L'a');
    }
  }
  return lower;
}

std::wstring Utf8ToWide(const char* src) {
  if (!src || src[0] == '\0') return std::wstring();
  const int len = static_cast<int>(std::strlen(src));
  const int needed = MultiByteToWideChar(CP_UTF8, 0, src, len, nullptr, 0);
  if (needed <= 0) return std::wstring();
  std::wstring out(static_cast<size_t>(needed), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, src, len, out.data(), needed);
  return out;
}

bool IsOwnAppId(const std::wstring& app_id) {
  const std::wstring lower = ToLowerWide(app_id);
  return lower.find(L"maprisma") != std::wstring::npos &&
         lower.find(L"radio") != std::wstring::npos;
}

GlobalSystemMediaTransportControlsSession PickSession(
    const GlobalSystemMediaTransportControlsSessionManager& manager,
    const std::wstring& target_id) {
  auto sessions = manager.GetSessions();
  if (!target_id.empty()) {
    const std::wstring target_lower = ToLowerWide(target_id);
    for (auto const& session : sessions) {
      if (!session) continue;
      const std::wstring id(session.SourceAppUserModelId().c_str());
      if (IsOwnAppId(id)) continue;
      if (ToLowerWide(id) == target_lower) {
        return session;
      }
    }
    return GlobalSystemMediaTransportControlsSession{nullptr};
  }
  GlobalSystemMediaTransportControlsSession paused_fallback{nullptr};
  for (auto const& session : sessions) {
    if (!session) continue;
    const std::wstring id(session.SourceAppUserModelId().c_str());
    if (IsOwnAppId(id)) continue;
    const auto pb = session.GetPlaybackInfo();
    if (!pb) continue;
    const auto status = pb.PlaybackStatus();
    if (status == GlobalSystemMediaTransportControlsSessionPlaybackStatus::Playing) {
      return session;
    }
    if (!paused_fallback &&
        status == GlobalSystemMediaTransportControlsSessionPlaybackStatus::Paused) {
      paused_fallback = session;
    }
  }
  return paused_fallback;
}

struct MtaScope {
  bool initialized = false;
  MtaScope() {
    try {
      winrt::init_apartment(winrt::apartment_type::multi_threaded);
      initialized = true;
    } catch (...) {
      // Thread may already have an apartment initialized.
      initialized = false;
    }
  }
  ~MtaScope() {
    if (initialized) {
      try {
        winrt::uninit_apartment();
      } catch (...) {
      }
    }
  }
};

#endif  // MAPRISMA_HAS_WINRT_SMTC

}  // namespace

extern "C" bool SmtcGetCurrentMedia(SmtcMediaInfo* out) {
  if (!out) return false;
  std::memset(out, 0, sizeof(*out));
#if !MAPRISMA_HAS_WINRT_SMTC
  return false;
#else
  try {
    MtaScope apartment;
    auto manager =
        GlobalSystemMediaTransportControlsSessionManager::RequestAsync().get();
    if (!manager) return false;
    auto session = PickSession(manager, std::wstring());
    if (!session) return false;
    auto props = session.TryGetMediaPropertiesAsync().get();
    if (!props) return false;
    const auto title = props.Title();
    if (title.empty()) return false;
    const auto pb = session.GetPlaybackInfo();
    const bool playing =
        pb &&
        pb.PlaybackStatus() ==
            GlobalSystemMediaTransportControlsSessionPlaybackStatus::Playing;
    out->valid = true;
    out->playing = playing;
    CopyHStringToUtf8(session.SourceAppUserModelId(), out->player_name,
                      sizeof(out->player_name));
    CopyHStringToUtf8(title, out->title, sizeof(out->title));
    CopyHStringToUtf8(props.Artist(), out->artist, sizeof(out->artist));
    CopyHStringToUtf8(props.AlbumTitle(), out->album, sizeof(out->album));
    return true;
  } catch (...) {
    out->valid = false;
    return false;
  }
#endif
}

extern "C" bool SmtcSendCommand(const char* command, const char* player_name) {
  if (!command || command[0] == '\0') return false;
#if !MAPRISMA_HAS_WINRT_SMTC
  (void)player_name;
  return false;
#else
  try {
    MtaScope apartment;
    const std::string cmd(command);
    const std::wstring target = Utf8ToWide(player_name);
    auto manager =
        GlobalSystemMediaTransportControlsSessionManager::RequestAsync().get();
    if (!manager) return false;
    auto session = PickSession(manager, target);
    if (!session) return false;
    if (cmd == "playPause") {
      return session.TryTogglePlayPauseAsync().get();
    } else if (cmd == "play") {
      return session.TryPlayAsync().get();
    } else if (cmd == "pause") {
      return session.TryPauseAsync().get();
    } else if (cmd == "next") {
      return session.TrySkipNextAsync().get();
    } else if (cmd == "previous") {
      return session.TrySkipPreviousAsync().get();
    }
    return false;
  } catch (...) {
    return false;
  }
#endif
}

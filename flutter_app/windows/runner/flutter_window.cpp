#include "flutter_window.h"

#include <flutter_windows.h>
#include <shellapi.h>
#include <windows.h>

#include "smtc_bridge.h"

#include <algorithm>
#include <cmath>
#include <optional>
#include <string>
#include <thread>
#include <variant>

#include "flutter/generated_plugin_registrant.h"

namespace {

constexpr UINT kWmSmtcCallback = WM_APP + 101;

void SetTitlebarDarkMode(HWND hwnd, bool dark) {
  if (!hwnd) return;
  HMODULE dwm = LoadLibraryExW(L"dwmapi.dll", nullptr,
                               LOAD_LIBRARY_SEARCH_SYSTEM32);
  if (!dwm) return;
  using DwmSetWindowAttributeFn = HRESULT(WINAPI*)(HWND, DWORD, LPCVOID, DWORD);
  auto fn = reinterpret_cast<DwmSetWindowAttributeFn>(
      GetProcAddress(dwm, "DwmSetWindowAttribute"));
  if (fn) {
    BOOL value = dark ? TRUE : FALSE;
    // 20 = DWMWA_USE_IMMERSIVE_DARK_MODE (Win11 / Win10 20H1+), 19 = older Win10.
    if (FAILED(fn(hwnd, 20, &value, sizeof(value)))) {
      fn(hwnd, 19, &value, sizeof(value));
    }
  }
  FreeLibrary(dwm);
}

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return std::wstring();
  int len = MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(),
                                static_cast<int>(utf8.size()), nullptr, 0);
  if (len <= 0) return std::wstring();
  std::wstring wide(static_cast<size_t>(len), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), static_cast<int>(utf8.size()),
                      &wide[0], len);
  return wide;
}

bool IsSafeExternalUri(const std::string& uri) {
  if (uri.empty() || uri.size() > 2048) return false;
  for (unsigned char c : uri) {
    if (c <= 0x20 || c == 0x7f || c == '"' || c == '\'' || c == '`' ||
        c == '\\') {
      return false;
    }
  }
  auto has_prefix = [&](const char* p) {
    const size_t n = std::char_traits<char>::length(p);
    return uri.size() > n && uri.compare(0, n, p) == 0;
  };
  return has_prefix("https://") || has_prefix("http://") ||
         has_prefix("spotify:") || has_prefix("apple:");
}

UINT WindowDpi(HWND hwnd) {
  if (!hwnd) return 96;
  const HMONITOR monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
  if (!monitor) return 96;
  const UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  return dpi > 0 ? dpi : 96;
}

SIZE ClientToWindowSize(HWND hwnd, int client_phys_w, int client_phys_h,
                        UINT dpi) {
  RECT r{0, 0, client_phys_w, client_phys_h};
  if (hwnd) {
    const DWORD style = static_cast<DWORD>(GetWindowLongPtrW(hwnd, GWL_STYLE));
    const DWORD ex_style =
        static_cast<DWORD>(GetWindowLongPtrW(hwnd, GWL_EXSTYLE));
    AdjustWindowRectExForDpi(&r, style, FALSE, ex_style, dpi);
  }
  return SIZE{r.right - r.left, r.bottom - r.top};
}

SIZE WindowToClientSize(HWND hwnd, int outer_phys_w, int outer_phys_h,
                        UINT dpi) {
  RECT zero{0, 0, 0, 0};
  if (hwnd) {
    const DWORD style = static_cast<DWORD>(GetWindowLongPtrW(hwnd, GWL_STYLE));
    const DWORD ex_style =
        static_cast<DWORD>(GetWindowLongPtrW(hwnd, GWL_EXSTYLE));
    AdjustWindowRectExForDpi(&zero, style, FALSE, ex_style, dpi);
  }
  const int frame_w = zero.right - zero.left;
  const int frame_h = zero.bottom - zero.top;
  return SIZE{std::max(0, outer_phys_w - frame_w),
              std::max(0, outer_phys_h - frame_h)};
}

void ResizeToLogical(HWND hwnd, int logical_w, int logical_h,
                     int min_logical_w, int min_logical_h) {
  if (!hwnd) return;
  const int clamped_w = std::max(min_logical_w, logical_w);
  const int clamped_h = std::max(min_logical_h, logical_h);
  const UINT dpi = WindowDpi(hwnd);
  const double scale = static_cast<double>(dpi) / 96.0;
  const SIZE outer = ClientToWindowSize(
      hwnd, static_cast<int>(std::lround(clamped_w * scale)),
      static_cast<int>(std::lround(clamped_h * scale)), dpi);
  SetWindowPos(hwnd, nullptr, 0, 0, outer.cx, outer.cy,
               SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
}

void ClampToMonitorWorkArea(HWND hwnd, int& x, int& y, int w, int h) {
  POINT pt{x, y};
  HMONITOR monitor = MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST);
  if (!monitor) return;
  MONITORINFO mi{};
  mi.cbSize = sizeof(mi);
  if (!GetMonitorInfoW(monitor, &mi)) return;
  const RECT& work = mi.rcWork;
  const int max_x = std::max<int>(work.left, work.right - w);
  const int max_y = std::max<int>(work.top, work.bottom - h);
  x = std::clamp<int>(x, work.left, max_x);
  y = std::clamp<int>(y, work.top, max_y);
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project,
                             bool start_floating,
                             bool start_small)
    : project_(project), floating_(start_floating) {
  if (start_floating) {
    min_width_ = start_small ? 320 : 300;
    min_height_ = start_small ? 360 : 110;
  }
}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "maprisma-radio/window",
          &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const auto& method = call.method_name();
        const auto* args = call.arguments();
        HWND hwnd = GetHandle();
        if (method == "titlebar") {
          if (args && std::holds_alternative<bool>(*args)) {
            SetTitlebarDarkMode(hwnd, std::get<bool>(*args));
          } else if (args &&
                     std::holds_alternative<flutter::EncodableMap>(*args)) {
            const auto& m = std::get<flutter::EncodableMap>(*args);
            auto it = m.find(flutter::EncodableValue("dark"));
            if (it != m.end() && std::holds_alternative<bool>(it->second)) {
              SetTitlebarDarkMode(hwnd, std::get<bool>(it->second));
            }
          }
          result->Success();
        } else if (method == "title") {
          if (hwnd && args && std::holds_alternative<std::string>(*args)) {
            SetWindowTextW(hwnd,
                           Utf8ToWide(std::get<std::string>(*args)).c_str());
          }
          result->Success();
        } else if (method == "guard") {
          if (args && std::holds_alternative<bool>(*args)) {
            guard_ = std::get<bool>(*args);
          }
          result->Success();
        } else if (method == "busy") {
          if (args && std::holds_alternative<bool>(*args)) {
            busy_ = std::get<bool>(*args);
          }
          result->Success();
        } else if (method == "minimize") {
          if (hwnd) ShowWindow(hwnd, SW_MINIMIZE);
          result->Success();
        } else if (method == "close") {
          closing_ = true;
          if (hwnd) PostMessage(hwnd, WM_CLOSE, 0, 0);
          result->Success();
        } else if (method == "hide") {
          if (hwnd) ShowWindow(hwnd, SW_HIDE);
          result->Success();
        } else if (method == "min_size") {
          if (args && std::holds_alternative<flutter::EncodableList>(*args)) {
            const auto& list = std::get<flutter::EncodableList>(*args);
            if (list.size() == 2 &&
                std::holds_alternative<int>(list[0]) &&
                std::holds_alternative<int>(list[1])) {
              min_width_ = std::max(300, std::get<int>(list[0]));
              min_height_ = std::max(110, std::get<int>(list[1]));
              if (hwnd && !IsZoomed(hwnd) && !IsIconic(hwnd)) {
                RECT rect{};
                if (GetWindowRect(hwnd, &rect)) {
                  const UINT dpi = WindowDpi(hwnd);
                  const double scale = static_cast<double>(dpi) / 96.0;
                  const SIZE min_outer = ClientToWindowSize(
                      hwnd, static_cast<int>(std::lround(min_width_ * scale)),
                      static_cast<int>(std::lround(min_height_ * scale)), dpi);
                  const int cur_w = rect.right - rect.left;
                  const int cur_h = rect.bottom - rect.top;
                  if (cur_w < min_outer.cx || cur_h < min_outer.cy) {
                    SetWindowPos(hwnd, nullptr, 0, 0,
                                 std::max(cur_w, static_cast<int>(min_outer.cx)),
                                 std::max(cur_h, static_cast<int>(min_outer.cy)),
                                 SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
                  }
                }
              }
            }
          }
          result->Success();
        } else if (method == "size") {
          if (hwnd && args &&
              std::holds_alternative<flutter::EncodableList>(*args)) {
            const auto& list = std::get<flutter::EncodableList>(*args);
            if (list.size() == 2 &&
                std::holds_alternative<int>(list[0]) &&
                std::holds_alternative<int>(list[1])) {
              ResizeToLogical(hwnd, std::get<int>(list[0]),
                              std::get<int>(list[1]), min_width_, min_height_);
            }
          }
          result->Success();
        } else if (method == "float") {
          if (args && std::holds_alternative<bool>(*args)) {
            const bool is_float = std::get<bool>(*args);
            floating_ = is_float;
            if (is_float && hwnd && IsZoomed(hwnd)) {
              ShowWindow(hwnd, SW_RESTORE);
            }
          }
          result->Success();
        } else if (method == "topmost") {
          if (hwnd && args && std::holds_alternative<bool>(*args)) {
            const bool topmost = std::get<bool>(*args);
            topmost_ = topmost;
            SetWindowPos(hwnd, topmost ? HWND_TOPMOST : HWND_NOTOPMOST, 0, 0, 0,
                         0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
          }
          result->Success();
        } else if (method == "open_external") {
          bool ok = false;
          if (args && std::holds_alternative<std::string>(*args)) {
            const auto& uri = std::get<std::string>(*args);
            if (IsSafeExternalUri(uri)) {
              const std::wstring wide = Utf8ToWide(uri);
              if (!wide.empty()) {
                const INT_PTR rc = reinterpret_cast<INT_PTR>(ShellExecuteW(
                    hwnd, L"open", wide.c_str(), nullptr, nullptr,
                    SW_SHOWNORMAL));
                ok = rc > 32;
              }
            }
          }
          result->Success(flutter::EncodableValue(ok));
        } else if (method == "position") {
          if (hwnd && args &&
              std::holds_alternative<flutter::EncodableList>(*args)) {
            const auto& list = std::get<flutter::EncodableList>(*args);
            if (list.size() == 2 &&
                std::holds_alternative<int>(list[0]) &&
                std::holds_alternative<int>(list[1])) {
              RECT rect{};
              GetWindowRect(hwnd, &rect);
              int phys_x = std::get<int>(list[0]);
              int phys_y = std::get<int>(list[1]);
              const int cur_w = std::max<int>(1, rect.right - rect.left);
              const int cur_h = std::max<int>(1, rect.bottom - rect.top);
              ClampToMonitorWorkArea(hwnd, phys_x, phys_y, cur_w, cur_h);
              SetWindowPos(hwnd, nullptr, phys_x, phys_y, 0, 0,
                           SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
            }
          }
          result->Success();
        } else if (method == "geometry") {
          if (!hwnd) {
            result->Success(flutter::EncodableValue());
            return;
          }
          RECT rect{};
          if (!GetWindowRect(hwnd, &rect)) {
            result->Success(flutter::EncodableValue());
            return;
          }
          const UINT dpi = WindowDpi(hwnd);
          const double scale = static_cast<double>(dpi) / 96.0;
          const SIZE client_phys = WindowToClientSize(
              hwnd, rect.right - rect.left, rect.bottom - rect.top, dpi);
          const int logical_w = static_cast<int>(
              std::lround(static_cast<double>(client_phys.cx) / scale));
          const int logical_h = static_cast<int>(
              std::lround(static_cast<double>(client_phys.cy) / scale));
          const bool free_window = !IsZoomed(hwnd) && !IsIconic(hwnd);
          flutter::EncodableMap map{
              {flutter::EncodableValue("width"),
               flutter::EncodableValue(logical_w)},
              {flutter::EncodableValue("height"),
               flutter::EncodableValue(logical_h)},
              {flutter::EncodableValue("x"),
               flutter::EncodableValue(static_cast<int>(rect.left))},
              {flutter::EncodableValue("y"),
               flutter::EncodableValue(static_cast<int>(rect.top))},
              {flutter::EncodableValue("free"),
               flutter::EncodableValue(free_window)},
          };
          result->Success(flutter::EncodableValue(map));
        } else {
          result->NotImplemented();
        }
      });

  smtc_state_ = std::make_shared<SmtcDispatchState>();
  smtc_state_->hwnd = GetHandle();
  smtc_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "com.maprisma.radio/smtc",
          &flutter::StandardMethodCodec::GetInstance());
  std::shared_ptr<SmtcDispatchState> smtc_state = smtc_state_;
  smtc_channel_->SetMethodCallHandler(
      [smtc_state](
          const flutter::MethodCall<flutter::EncodableValue>& call,
          std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
              result) {
        const auto& method = call.method_name();
        if (method == "getCurrentMedia") {
          if (smtc_state->poll_in_flight.exchange(true)) {
            result->Success(flutter::EncodableValue());
            return;
          }
          uint64_t req_id = 0;
          {
            std::lock_guard<std::mutex> lock(smtc_state->mu);
            if (!smtc_state->alive || !smtc_state->hwnd) return;
            req_id = smtc_state->next_id++;
            smtc_state->results.emplace(req_id, std::move(result));
          }
          std::thread([smtc_state, req_id]() {
            SmtcMediaInfo info{};
            const bool ok = SmtcGetCurrentMedia(&info) && info.valid;
            smtc_state->poll_in_flight.store(false);
            HWND target_hwnd = nullptr;
            {
              std::lock_guard<std::mutex> lock(smtc_state->mu);
              if (!smtc_state->alive || !smtc_state->hwnd) return;
              target_hwnd = smtc_state->hwnd;
              smtc_state->pending.push_back([smtc_state, req_id, ok, info]() {
                std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                    res;
                {
                  std::lock_guard<std::mutex> lock(smtc_state->mu);
                  auto it = smtc_state->results.find(req_id);
                  if (it == smtc_state->results.end()) return;
                  res = std::move(it->second);
                  smtc_state->results.erase(it);
                }
                if (!ok) {
                  res->Success(flutter::EncodableValue());
                  return;
                }
                flutter::EncodableMap map{
                    {flutter::EncodableValue("playerName"),
                     flutter::EncodableValue(std::string(info.player_name))},
                    {flutter::EncodableValue("status"),
                     flutter::EncodableValue(
                         std::string(info.playing ? "Playing" : "Paused"))},
                    {flutter::EncodableValue("title"),
                     flutter::EncodableValue(std::string(info.title))},
                    {flutter::EncodableValue("artist"),
                     flutter::EncodableValue(std::string(info.artist))},
                    {flutter::EncodableValue("album"),
                     flutter::EncodableValue(std::string(info.album))},
                };
                res->Success(flutter::EncodableValue(map));
              });
            }
            PostMessageW(target_hwnd, kWmSmtcCallback, 0, 0);
          }).detach();
        } else if (method == "playPause" || method == "play" ||
                   method == "pause" || method == "next" ||
                   method == "previous") {
          std::string target_player;
          if (call.arguments()) {
            if (const auto* s =
                    std::get_if<std::string>(call.arguments())) {
              target_player = *s;
            }
          }
          const std::string cmd = method;
          uint64_t req_id = 0;
          {
            std::lock_guard<std::mutex> lock(smtc_state->mu);
            if (!smtc_state->alive || !smtc_state->hwnd) return;
            req_id = smtc_state->next_id++;
            smtc_state->results.emplace(req_id, std::move(result));
          }
          std::thread([smtc_state, req_id, cmd, target_player]() {
            const bool ok = SmtcSendCommand(cmd.c_str(), target_player.c_str());
            HWND target_hwnd = nullptr;
            {
              std::lock_guard<std::mutex> lock(smtc_state->mu);
              if (!smtc_state->alive || !smtc_state->hwnd) return;
              target_hwnd = smtc_state->hwnd;
              smtc_state->pending.push_back([smtc_state, req_id, ok]() {
                std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                    res;
                {
                  std::lock_guard<std::mutex> lock(smtc_state->mu);
                  auto it = smtc_state->results.find(req_id);
                  if (it == smtc_state->results.end()) return;
                  res = std::move(it->second);
                  smtc_state->results.erase(it);
                }
                res->Success(flutter::EncodableValue(ok));
              });
            }
            PostMessageW(target_hwnd, kWmSmtcCallback, 0, 0);
          }).detach();
        } else {
          result->NotImplemented();
        }
      });

  tray_host_.Initialize(
      flutter_controller_->engine()->messenger(), GetHandle(),
      WindowsTrayConfig{L"radio", L"Maprisma Audio Atlas",
                        L"Maprisma Audio Atlas", false},
      [this]() {
        HWND hwnd = GetHandle();
        if (guard_ && window_channel_) {
          window_channel_->InvokeMethod("close-request", nullptr);
        } else if (hwnd) {
          ::PostMessageW(hwnd, WM_CLOSE, 0, 0);
        }
      });
  tray_host_.SetOpenArgsHandler([this](const std::vector<std::string>& args) {
    if (!window_channel_ || args.empty()) return;
    flutter::EncodableList open_args;
    std::vector<std::string> controls;
    for (size_t i = 0; i < args.size(); ++i) {
      if (args[i] == "--control" && i + 1 < args.size()) {
        controls.push_back(args[i + 1]);
        ++i;
      } else {
        open_args.emplace_back(args[i]);
      }
    }
    if (!open_args.empty()) {
      window_channel_->InvokeMethod(
          "open",
          std::make_unique<flutter::EncodableValue>(std::move(open_args)));
    }
    for (const auto& cmd : controls) {
      window_channel_->InvokeMethod(
          "control", std::make_unique<flutter::EncodableValue>(cmd));
    }
  });

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    if (!tray_host_.ShouldStartHidden()) {
      this->Show();
    }
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  tray_host_.Shutdown();
  if (smtc_state_) {
    std::lock_guard<std::mutex> lock(smtc_state_->mu);
    smtc_state_->alive = false;
    smtc_state_->hwnd = nullptr;
    smtc_state_->pending.clear();
    smtc_state_->results.clear();
  }
  if (smtc_channel_) {
    smtc_channel_->SetMethodCallHandler(nullptr);
    smtc_channel_.reset();
  }
  if (window_channel_) {
    window_channel_->SetMethodCallHandler(nullptr);
    window_channel_.reset();
  }
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  if (auto tray_res =
          tray_host_.HandleMessage(hwnd, message, wparam, lparam)) {
    return *tray_res;
  }

  switch (message) {
    case kWmSmtcCallback: {
      std::deque<std::function<void()>> batch;
      if (smtc_state_) {
        std::lock_guard<std::mutex> lock(smtc_state_->mu);
        if (!smtc_state_->alive) return 0;
        batch.swap(smtc_state_->pending);
      }
      for (auto& cb : batch) {
        if (cb) cb();
      }
      return 0;
    }
    case WM_SHOWWINDOW:
      if (wparam == TRUE && topmost_) {
        SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, 0, 0,
                     SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
      }
      break;
    case WM_COPYDATA: {
      // Settings tray protocol. Only existing local player actions are accepted.
      const auto* data = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
      if (!data || data->dwData != 0x4D525431 || !data->lpData ||
          !data->cbData || data->cbData > 256 || !guard_ || !window_channel_)
        return FALSE;
      const std::string command(static_cast<const char*>(data->lpData), data->cbData);
      using Value = flutter::EncodableValue;
      if (command == "full" || command == "small" || command == "widget") {
        window_channel_->InvokeMethod("open", std::make_unique<Value>(
            flutter::EncodableList{Value("--view"), Value(command)}));
        ShowWindow(hwnd, IsIconic(hwnd) ? SW_RESTORE : SW_SHOW);
        SetForegroundWindow(hwnd);
        return TRUE;
      }
      const bool favorite = command.rfind("play-fav:", 0) == 0 &&
          command.size() > 9 && command.find_first_not_of(
              "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.:", 9)
              == std::string::npos;
      if (!favorite && command != "play" && command != "pause" && command != "stop")
        return FALSE;
      window_channel_->InvokeMethod("control", std::make_unique<Value>(command));
      return TRUE;
    }
    case WM_CLOSE:
      if (closing_) {
        closing_ = false;
        break;
      }
      if (tray_host_.ShouldHideOnClose()) {
        tray_host_.HideWindowToTray();
        return 0;
      }
      if (guard_ && window_channel_) {
        window_channel_->InvokeMethod("close-request", nullptr);
        return 0;
      }
      break;
    case WM_GETMINMAXINFO: {
      auto* mmi = reinterpret_cast<MINMAXINFO*>(lparam);
      const UINT dpi = WindowDpi(hwnd);
      const double scale = static_cast<double>(dpi) / 96.0;
      const SIZE min_outer = ClientToWindowSize(
          hwnd, static_cast<int>(std::lround(min_width_ * scale)),
          static_cast<int>(std::lround(min_height_ * scale)), dpi);
      mmi->ptMinTrackSize.x = static_cast<LONG>(min_outer.cx);
      mmi->ptMinTrackSize.y = static_cast<LONG>(min_outer.cy);
      return 0;
    }
    case WM_FONTCHANGE:
      if (flutter_controller_ && flutter_controller_->engine()) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

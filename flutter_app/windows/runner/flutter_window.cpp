#include "flutter_window.h"

#include <flutter_windows.h>
#include <windows.h>

#include <algorithm>
#include <cmath>
#include <optional>
#include <string>
#include <variant>

#include "flutter/generated_plugin_registrant.h"

namespace {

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

double WindowScale(HWND hwnd) {
  if (!hwnd) return 1.0;
  const HMONITOR monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
  if (!monitor) return 1.0;
  const UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  return dpi > 0 ? static_cast<double>(dpi) / 96.0 : 1.0;
}

void ResizeToLogical(HWND hwnd, int logical_w, int logical_h,
                     int min_logical_w, int min_logical_h) {
  if (!hwnd) return;
  const int clamped_w = std::max(min_logical_w, logical_w);
  const int clamped_h = std::max(min_logical_h, logical_h);
  const double scale = WindowScale(hwnd);
  const int phys_w = static_cast<int>(std::lround(clamped_w * scale));
  const int phys_h = static_cast<int>(std::lround(clamped_h * scale));
  SetWindowPos(hwnd, nullptr, 0, 0, phys_w, phys_h,
               SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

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
              min_height_ = std::max(320, std::get<int>(list[1]));
              if (hwnd && !IsZoomed(hwnd) && !IsIconic(hwnd)) {
                RECT rect{};
                if (GetWindowRect(hwnd, &rect)) {
                  const double scale = WindowScale(hwnd);
                  const int min_phys_w =
                      static_cast<int>(std::lround(min_width_ * scale));
                  const int min_phys_h =
                      static_cast<int>(std::lround(min_height_ * scale));
                  const int cur_w = rect.right - rect.left;
                  const int cur_h = rect.bottom - rect.top;
                  if (cur_w < min_phys_w || cur_h < min_phys_h) {
                    SetWindowPos(hwnd, nullptr, 0, 0,
                                 std::max(cur_w, min_phys_w),
                                 std::max(cur_h, min_phys_h),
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
          const double scale = WindowScale(hwnd);
          const int logical_w = static_cast<int>(
              std::lround(static_cast<double>(rect.right - rect.left) / scale));
          const int logical_h = static_cast<int>(
              std::lround(static_cast<double>(rect.bottom - rect.top) / scale));
          const bool free_window = !IsZoomed(hwnd) && !IsIconic(hwnd);
          flutter::EncodableMap map{
              {flutter::EncodableValue("width"),
               flutter::EncodableValue(logical_w)},
              {flutter::EncodableValue("height"),
               flutter::EncodableValue(logical_h)},
              {flutter::EncodableValue("free"),
               flutter::EncodableValue(free_window)},
          };
          result->Success(flutter::EncodableValue(map));
        } else {
          result->NotImplemented();
        }
      });

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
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

  switch (message) {
    case WM_CLOSE:
      if (closing_) {
        closing_ = false;
        break;
      }
      if (guard_ && window_channel_) {
        window_channel_->InvokeMethod("close-request", nullptr);
        return 0;
      }
      break;
    case WM_GETMINMAXINFO: {
      auto* mmi = reinterpret_cast<MINMAXINFO*>(lparam);
      const double scale = WindowScale(hwnd);
      mmi->ptMinTrackSize.x =
          static_cast<LONG>(std::lround(min_width_ * scale));
      mmi->ptMinTrackSize.y =
          static_cast<LONG>(std::lround(min_height_ * scale));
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

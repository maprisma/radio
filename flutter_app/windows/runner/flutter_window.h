#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <atomic>
#include <cstdint>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <unordered_map>

#include "win32_window.h"
#include "windows_tray.h"

struct SmtcDispatchState {
  std::mutex mu;
  HWND hwnd = nullptr;
  bool alive = true;
  std::atomic<bool> poll_in_flight{false};
  uint64_t next_id = 1;
  std::unordered_map<
      uint64_t,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>>
      results;
  std::deque<std::function<void()>> pending;
};

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project,
                         bool start_floating = false,
                         bool start_small = false);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // Channel for Maprisma window/titlebar controls.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      window_channel_;

  // Channel for native Windows SMTC external media bridge.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      smtc_channel_;
  std::shared_ptr<SmtcDispatchState> smtc_state_;

  int min_width_ = 600;
  int min_height_ = 540;
  bool floating_ = false;
  bool topmost_ = false;
  bool guard_ = false;
  bool busy_ = false;
  bool closing_ = false;

  WindowsTrayHost tray_host_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_

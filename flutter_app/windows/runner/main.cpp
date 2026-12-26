#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <algorithm>
#include <cctype>
#include <cwctype>
#include <string>
#include <vector>

#include "flutter_window.h"
#include "utils.h"
#include "windows_tray.h"

namespace {

std::string LowerAscii(std::string s) {
  std::transform(s.begin(), s.end(), s.begin(), [](unsigned char c) {
    return static_cast<char>(std::tolower(c));
  });
  return s;
}

std::wstring ReadEnvVarWide(const wchar_t* name) {
  DWORD needed = ::GetEnvironmentVariableW(name, nullptr, 0);
  if (needed == 0) return L"";
  std::wstring wide(needed, L'\0');
  DWORD written = ::GetEnvironmentVariableW(name, wide.data(), needed);
  if (written == 0) return L"";
  wide.resize(written);
  return wide;
}

bool IsAbsoluteWindowsPath(const std::wstring& path) {
  if (path.size() >= 3 && std::iswalpha(path[0]) && path[1] == L':' &&
      (path[2] == L'\\' || path[2] == L'/')) {
    return true;
  }
  return path.size() >= 2 &&
         ((path[0] == L'\\' && path[1] == L'\\') ||
          (path[0] == L'/' && path[1] == L'/'));
}

std::string ReadSettingsJson() {
  std::wstring root;
  if (auto xdg = ReadEnvVarWide(L"XDG_CONFIG_HOME");
      !xdg.empty() && IsAbsoluteWindowsPath(xdg)) {
    root = xdg;
  } else if (auto appdata = ReadEnvVarWide(L"APPDATA"); !appdata.empty()) {
    root = appdata;
  } else if (auto profile = ReadEnvVarWide(L"USERPROFILE"); !profile.empty()) {
    root = profile + L"\\AppData\\Roaming";
  }
  if (root.empty()) return "";
  const std::wstring path = root + L"\\maprisma-radio\\settings.json";
  const DWORD attrs = ::GetFileAttributesW(path.c_str());
  if (attrs == INVALID_FILE_ATTRIBUTES ||
      (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0 ||
      (attrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
    return "";
  }
  HANDLE file = ::CreateFileW(path.c_str(), GENERIC_READ,
                              FILE_SHARE_READ | FILE_SHARE_WRITE |
                                  FILE_SHARE_DELETE,
                              nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL,
                              nullptr);
  if (file == INVALID_HANDLE_VALUE) return "";
  LARGE_INTEGER size{};
  std::string contents;
  constexpr LONGLONG kMaxSettingsBytes = 64 * 1024;
  if (::GetFileSizeEx(file, &size) && size.QuadPart > 0 &&
      size.QuadPart <= kMaxSettingsBytes) {
    contents.resize(static_cast<size_t>(size.QuadPart));
    DWORD read = 0;
    if (::ReadFile(file, contents.data(),
                   static_cast<DWORD>(contents.size()), &read, nullptr)) {
      contents.resize(read);
    } else {
      contents.clear();
    }
  }
  ::CloseHandle(file);
  return contents;
}

void ResolveInitialWindowMode(const std::vector<std::string>& args,
                              bool* out_floating,
                              bool* out_small) {
  std::string explicit_mode;
  for (size_t i = 0; i < args.size(); ++i) {
    const auto& a = args[i];
    if (a == "--widget") {
      explicit_mode = "widget";
    } else if (a == "--full") {
      explicit_mode = "full";
    } else if (a == "--view" && i + 1 < args.size()) {
      const std::string v = LowerAscii(args[i + 1]);
      if (v == "widget" || v == "small" || v == "full") {
        explicit_mode = v;
      }
      ++i;
    }
  }
  std::string mode = explicit_mode;
  if (mode.empty()) {
    const std::string json = ReadSettingsJson();
    if (json.find("\"default_view\"") != std::string::npos) {
      if (json.find("\"default_view\":\"widget\"") != std::string::npos ||
          json.find("\"default_view\": \"widget\"") != std::string::npos) {
        mode = "widget";
      } else if (json.find("\"default_view\":\"small\"") != std::string::npos ||
                 json.find("\"default_view\": \"small\"") != std::string::npos) {
        mode = "small";
      } else {
        mode = "full";
      }
    } else if (json.find("\"start_small_view\":true") != std::string::npos ||
               json.find("\"start_small_view\": true") != std::string::npos) {
      mode = "small";
    } else {
      mode = "full";
    }
  }
  *out_floating = (mode == "widget" || mode == "small");
  *out_small = (mode == "small");
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  if (WindowsTrayHost::ActivateExistingInstance(
          L"radio", WindowsTrayHost::HasTrayArg())) {
    ::CoUninitialize();
    return EXIT_SUCCESS;
  }

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  bool start_floating = false;
  bool start_small = false;
  ResolveInitialWindowMode(command_line_arguments, &start_floating,
                           &start_small);

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project, start_floating, start_small);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size =
      start_floating ? Win32Window::Size(380, 520)
                     : Win32Window::Size(1280, 720);
  if (!window.Create(L"Maprisma Radio", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}

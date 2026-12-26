#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <flutter_windows.h>
#include <wincred.h>

#include <algorithm>
#include <cwchar>
#include <optional>
#include <string>
#include <variant>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"
#include "utils.h"

namespace {
constexpr UINT kTrayEvent = WM_APP + 1;
constexpr int kSettings = 1;
constexpr int kQuit = 2;
constexpr int kManagement = 3;
constexpr int kPanelWidth = 320;

std::wstring Utf16FromUtf8(const std::string& utf8) {
  if (utf8.empty()) return {};
  const int needed = MultiByteToWideChar(
      CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(),
      static_cast<int>(utf8.size()), nullptr, 0);
  if (needed <= 0) return {};
  std::wstring out(static_cast<size_t>(needed), L'\0');
  const int written = MultiByteToWideChar(
      CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(),
      static_cast<int>(utf8.size()), out.data(), needed);
  if (written != needed) return {};
  return out;
}

std::optional<std::string> MapString(const flutter::EncodableMap* map,
                                     const char* key) {
  if (!map) return std::nullopt;
  const auto it = map->find(flutter::EncodableValue(key));
  if (it == map->end()) return std::nullopt;
  if (const auto* value = std::get_if<std::string>(&it->second)) return *value;
  return std::nullopt;
}
}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  HWND window = GetHandle();
  SetWindowLongPtr(window, GWL_STYLE, WS_POPUP | WS_CLIPCHILDREN);
  SetWindowLongPtr(window, GWL_EXSTYLE, WS_EX_TOOLWINDOW);
  SetWindowPos(window, nullptr, 0, 0, 0, 0,
               SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_FRAMECHANGED);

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

  RegisterTrayIcon();
  if (!tray_registered_) {
    SetWindowLongPtr(window, GWL_EXSTYLE, WS_EX_APPWINDOW);
  }
  taskbar_created_ = RegisterWindowMessageW(L"TaskbarCreated");

  panel_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "top.hylcreative.xuanhui/panel",
      &flutter::StandardMethodCodec::GetInstance());
  panel_channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "ready") {
      ShowPanel();
    } else if (call.method_name() == "hide") {
      HidePanel();
    } else if (call.method_name() == "setHeight") {
      if (const auto* height = std::get_if<int32_t>(call.arguments())) {
        panel_height_ = std::clamp(*height, 140, 460);
        if (!managing_) PositionPanel();
      }
    } else if (call.method_name() == "showManagement") {
      ShowManagement();
    } else if (call.method_name() == "showQuick") {
      ShowPanel();
    } else if (call.method_name() == "clientName") {
      wchar_t name[MAX_COMPUTERNAME_LENGTH + 1]{};
      DWORD length = MAX_COMPUTERNAME_LENGTH + 1;
      if (GetComputerNameW(name, &length)) {
        result->Success(flutter::EncodableValue(Utf8FromUtf16(name)));
      } else {
        result->Success();
      }
      return;
    } else if (call.method_name() == "windowAction") {
      if (const auto* action = std::get_if<std::string>(call.arguments())) {
        if (*action == "close") CloseManagement();
        if (*action == "minimize") ShowWindow(GetHandle(), SW_MINIMIZE);
        if (*action == "maximize") {
          ShowWindow(GetHandle(), IsZoomed(GetHandle()) ? SW_RESTORE : SW_MAXIMIZE);
        }
        if (*action == "drag") {
          POINT cursor{};
          GetCursorPos(&cursor);
          ReleaseCapture();
          PostMessageW(GetHandle(), WM_NCLBUTTONDOWN, HTCAPTION,
                       MAKELPARAM(cursor.x, cursor.y));
        }
      }
    } else {
      result->NotImplemented();
      return;
    }
    result->Success();
  });

  credentials_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "top.hylcreative.xuanhui/credentials",
          &flutter::StandardMethodCodec::GetInstance());
  credentials_channel_->SetMethodCallHandler([](const auto& call, auto result) {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    const auto key = MapString(args, "key");
    if (!key || key->empty()) {
      result->Error("invalid_args", "Missing credential key");
      return;
    }
    const std::wstring wide_key = Utf16FromUtf8(*key);
    if (wide_key.empty()) {
      result->Error("invalid_args", "Invalid credential key");
      return;
    }
    const std::wstring target = L"XuanHui:" + wide_key;
    if (call.method_name() == "read") {
      PCREDENTIALW cred = nullptr;
      if (CredReadW(target.c_str(), CRED_TYPE_GENERIC, 0, &cred)) {
        std::string secret;
        if (cred->CredentialBlob && cred->CredentialBlobSize > 0) {
          secret.assign(reinterpret_cast<const char*>(cred->CredentialBlob),
                        cred->CredentialBlobSize);
        }
        CredFree(cred);
        result->Success(flutter::EncodableValue(secret));
      } else if (GetLastError() == ERROR_NOT_FOUND) {
        result->Success(flutter::EncodableValue());
      } else {
        result->Error("credential_read_failed",
                      "Failed to read Windows credential");
      }
      return;
    }
    if (call.method_name() == "write") {
      const auto value = MapString(args, "value");
      if (!value) {
        result->Error("invalid_args", "Missing credential value");
        return;
      }
      CREDENTIALW cred{};
      cred.Type = CRED_TYPE_GENERIC;
      cred.TargetName = const_cast<LPWSTR>(target.c_str());
      cred.UserName = const_cast<LPWSTR>(wide_key.c_str());
      cred.CredentialBlobSize = static_cast<DWORD>(value->size());
      cred.CredentialBlob =
          reinterpret_cast<LPBYTE>(const_cast<char*>(value->data()));
      cred.Persist = CRED_PERSIST_LOCAL_MACHINE;
      if (CredWriteW(&cred, 0)) {
        result->Success();
      } else {
        result->Error("credential_write_failed",
                      "Failed to write Windows credential");
      }
      return;
    }
    if (call.method_name() == "delete") {
      if (CredDeleteW(target.c_str(), CRED_TYPE_GENERIC, 0) ||
          GetLastError() == ERROR_NOT_FOUND) {
        result->Success();
      } else {
        result->Error("credential_delete_failed",
                      "Failed to delete Windows credential");
      }
      return;
    }
    result->NotImplemented();
  });
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::RegisterTrayIcon() {
  tray_icon_.cbSize = sizeof(tray_icon_);
  tray_icon_.hWnd = GetHandle();
  tray_icon_.uID = 1;
  tray_icon_.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP;
  tray_icon_.uCallbackMessage = kTrayEvent;
  tray_icon_.hIcon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  wcscpy_s(tray_icon_.szTip, L"\u7384\u6656 XuanHui");
  tray_registered_ = Shell_NotifyIconW(NIM_ADD, &tray_icon_) != FALSE;
  if (tray_registered_) {
    tray_icon_.uVersion = NOTIFYICON_VERSION_4;
    Shell_NotifyIconW(NIM_SETVERSION, &tray_icon_);
  }
}

void FlutterWindow::PositionPanel() {
  NOTIFYICONIDENTIFIER identifier{};
  identifier.cbSize = sizeof(identifier);
  identifier.hWnd = GetHandle();
  identifier.uID = tray_icon_.uID;
  RECT anchor{};
  const bool anchored = SUCCEEDED(Shell_NotifyIconGetRect(&identifier, &anchor));
  POINT cursor{};
  GetCursorPos(&cursor);
  HMONITOR monitor = anchored ? MonitorFromRect(&anchor, MONITOR_DEFAULTTONEAREST)
                             : MonitorFromPoint(cursor, MONITOR_DEFAULTTONEAREST);
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  if (!GetMonitorInfoW(monitor, &info)) return;

  const RECT work = info.rcWork;
  const int dpi = static_cast<int>(FlutterDesktopGetDpiForMonitor(monitor));
  const LONG width = std::min<LONG>(MulDiv(kPanelWidth, dpi, 96), work.right - work.left);
  const LONG height = std::min<LONG>(MulDiv(panel_height_, dpi, 96), work.bottom - work.top);
  const LONG gap = MulDiv(8, dpi, 96);
  const LONG left = anchored ? (anchor.left + anchor.right - width) / 2 : work.right - width - gap;
  LONG top = anchored ? anchor.top - height - gap : work.bottom - height - gap;
  if (anchored && top < work.top) top = anchor.bottom + gap;
  SetWindowPos(GetHandle(), HWND_TOPMOST,
               std::clamp(left, work.left, work.right - width),
               std::clamp(top, work.top, work.bottom - height), width, height,
               SWP_NOACTIVATE);
}

void FlutterWindow::ShowPanel() {
  if (managing_) {
    managing_ = false;
    ShowWindow(GetHandle(), SW_HIDE);
    if (IsZoomed(GetHandle())) ShowWindow(GetHandle(), SW_RESTORE);
    SetWindowLongPtr(GetHandle(), GWL_STYLE, WS_POPUP | WS_CLIPCHILDREN);
    SetWindowLongPtr(GetHandle(), GWL_EXSTYLE, tray_registered_ ? WS_EX_TOOLWINDOW : WS_EX_APPWINDOW);
    SetWindowPos(GetHandle(), nullptr, 0, 0, 0, 0,
        SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_FRAMECHANGED);
  }
  PositionPanel();
  ShowWindow(GetHandle(), SW_SHOW);
  SetForegroundWindow(GetHandle());
  if (panel_channel_) panel_channel_->InvokeMethod("shown", nullptr);
}

void FlutterWindow::HidePanel() {
  if (managing_ || !tray_registered_ || !IsWindowVisible(GetHandle())) return;
  ShowWindow(GetHandle(), SW_HIDE);
  if (panel_channel_) panel_channel_->InvokeMethod("hidden", nullptr);
}

void FlutterWindow::ShowManagement() {
  if (managing_) {
    ShowWindow(GetHandle(), IsIconic(GetHandle()) ? SW_RESTORE : SW_SHOW);
    SetForegroundWindow(GetHandle());
    return;
  }
  managing_ = true;
  HWND window = GetHandle();
  HMONITOR monitor = MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST);
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  if (!GetMonitorInfoW(monitor, &info)) return;
  const auto work = info.rcWork;
  const int dpi = static_cast<int>(FlutterDesktopGetDpiForMonitor(monitor));
  const LONG width = std::min<LONG>(MulDiv(960, dpi, 96), work.right - work.left);
  const LONG height = std::min<LONG>(MulDiv(640, dpi, 96), work.bottom - work.top);
  ShowWindow(window, SW_HIDE);
  SetWindowLongPtr(window, GWL_STYLE, WS_POPUP | WS_CLIPCHILDREN |
      WS_THICKFRAME | WS_MINIMIZEBOX | WS_MAXIMIZEBOX);
  SetWindowLongPtr(window, GWL_EXSTYLE, WS_EX_APPWINDOW);
  SetWindowPos(window, HWND_NOTOPMOST, (work.left + work.right - width) / 2,
      (work.top + work.bottom - height) / 2, width, height, SWP_FRAMECHANGED);
  ShowWindow(window, SW_SHOW);
  SetForegroundWindow(window);
  if (panel_channel_) panel_channel_->InvokeMethod("shown", nullptr);
}

void FlutterWindow::CloseManagement() {
  if (!managing_) return;
  if (tray_registered_) {
    ShowWindow(GetHandle(), SW_HIDE);
    if (panel_channel_) {
      panel_channel_->InvokeMethod("hidden", nullptr);
      panel_channel_->InvokeMethod("openQuick", nullptr);
    }
  } else {
    if (panel_channel_) panel_channel_->InvokeMethod("openQuick", nullptr);
    ShowPanel();
  }
}

void FlutterWindow::ShowTrayMenu() {
  HMENU menu = CreatePopupMenu();
  if (!menu) return;
  AppendMenuW(menu, MF_STRING, kManagement, L"\u8bbe\u5907\u7ba1\u7406");
  AppendMenuW(menu, MF_STRING, kSettings, L"\u672c\u673a\u8fde\u63a5\u504f\u597d");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kQuit, L"\u9000\u51fa\u7384\u6656");
  POINT cursor{};
  GetCursorPos(&cursor);
  SetForegroundWindow(GetHandle());
  const UINT action = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON,
                                     cursor.x, cursor.y, 0, GetHandle(), nullptr);
  DestroyMenu(menu);
  PostMessageW(GetHandle(), WM_NULL, 0, 0);
  if (action == kSettings) {
    if (panel_channel_) panel_channel_->InvokeMethod("openSettings", nullptr);
    ShowPanel();
  } else if (action == kManagement) {
    ShowManagement();
    if (panel_channel_) panel_channel_->InvokeMethod("openManagement", nullptr);
  } else if (action == kQuit) {
    DestroyWindow(GetHandle());
  }
}

void FlutterWindow::OnDestroy() {
  if (tray_registered_) {
    Shell_NotifyIconW(NIM_DELETE, &tray_icon_);
    tray_registered_ = false;
  }
  credentials_channel_.reset();
  panel_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (taskbar_created_ != 0 && message == taskbar_created_) {
    RegisterTrayIcon();
    return 0;
  }
  if (message == kTrayEvent) {
    const UINT event = LOWORD(lparam);
    if (event == NIN_SELECT || event == NIN_KEYSELECT) {
      if (panel_channel_) panel_channel_->InvokeMethod("openQuick", nullptr);
      ShowPanel();
    }
    if (event == WM_CONTEXTMENU) ShowTrayMenu();
    return 0;
  }
  if (message == WM_ACTIVATE && LOWORD(wparam) == WA_INACTIVE) {
    HidePanel();
    return 0;
  }
  if (message == WM_CLOSE && tray_registered_) {
    if (managing_) CloseManagement();
    else HidePanel();
    return 0;
  }
  if (message == WM_GETMINMAXINFO && managing_) {
    auto* info = reinterpret_cast<MINMAXINFO*>(lparam);
    const UINT dpi = GetDpiForWindow(hwnd);
    info->ptMinTrackSize.x = MulDiv(680, dpi, 96);
    info->ptMinTrackSize.y = MulDiv(440, dpi, 96);
    return 0;
  }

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
    case WM_FONTCHANGE:
      if (flutter_controller_) flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

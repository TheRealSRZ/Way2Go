#include "tray_icon.h"

#include <shellapi.h>
#include <windowsx.h>

#include <cwchar>
#include <utility>

#include "resource.h"

namespace {

constexpr wchar_t kWindowClass[] = L"Way2GoNotificationArea";

// The only icon of this window.
constexpr UINT kIconId = 1;

// Sent by the notification area about the icon.
constexpr UINT kIconMessage = WM_APP + 1;
// Posted by the menu, with one of the commands below.
constexpr UINT kCommandMessage = WM_APP + 2;

constexpr UINT kCommandOpen = 1;
constexpr UINT kCommandQuit = 2;

NOTIFYICONDATAW IconData(HWND window) {
  NOTIFYICONDATAW data = {};
  data.cbSize = sizeof(data);
  data.hWnd = window;
  data.uID = kIconId;
  return data;
}

// Copies |text| into a fixed field of a Windows structure. Text that does not
// fit ends in an ellipsis, never in half a character.
template <size_t size>
void CopyText(const std::wstring& text, wchar_t (&field)[size]) {
  static_assert(size > 2, "no room for a character and an ellipsis");
  size_t length = text.size();
  const bool cut = length > size - 1;
  if (cut) {
    length = size - 2;
    // Characters outside the Basic Multilingual Plane, such as most emoji, are
    // two units long. Do not keep only the first one.
    if (IS_HIGH_SURROGATE(text[length - 1])) {
      --length;
    }
  }
  ::wmemcpy(field, text.c_str(), length);
  if (cut) {
    field[length++] = L'\x2026';
  }
  field[length] = L'\0';
}

HICON LoadAppIcon(int width_metric, int height_metric, UINT dpi) {
  return static_cast<HICON>(::LoadImageW(
      ::GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
      ::GetSystemMetricsForDpi(width_metric, dpi),
      ::GetSystemMetricsForDpi(height_metric, dpi), LR_DEFAULTCOLOR));
}

}  // namespace

TrayIcon::TrayIcon(std::function<void()> on_open, std::function<void()> on_quit)
    : on_open_(std::move(on_open)), on_quit_(std::move(on_quit)) {
  taskbar_created_ = ::RegisterWindowMessageW(L"TaskbarCreated");

  WNDCLASSW window_class = {};
  window_class.lpfnWndProc = TrayIcon::WndProc;
  window_class.hInstance = ::GetModuleHandleW(nullptr);
  window_class.lpszClassName = kWindowClass;
  ::RegisterClassW(&window_class);

  // An ordinary window that stays hidden. A message-only window would never
  // hear about a new taskbar.
  window_ = ::CreateWindowExW(WS_EX_TOOLWINDOW, kWindowClass, L"", WS_POPUP, 0,
                              0, 0, 0, nullptr, nullptr,
                              window_class.hInstance, nullptr);
  if (window_ != nullptr) {
    ::SetWindowLongPtrW(window_, GWLP_USERDATA,
                        reinterpret_cast<LONG_PTR>(this));
  }
}

TrayIcon::~TrayIcon() {
  if (window_ != nullptr) {
    NOTIFYICONDATAW data = IconData(window_);
    ::Shell_NotifyIconW(NIM_DELETE, &data);
    ::SetWindowLongPtrW(window_, GWLP_USERDATA, 0);
    ::DestroyWindow(window_);
  }
  ::UnregisterClassW(kWindowClass, ::GetModuleHandleW(nullptr));
  if (small_icon_ != nullptr) {
    ::DestroyIcon(small_icon_);
  }
  if (large_icon_ != nullptr) {
    ::DestroyIcon(large_icon_);
  }
}

void TrayIcon::SetLabels(const std::wstring& tooltip, const std::wstring& open,
                         const std::wstring& quit) {
  tooltip_ = tooltip;
  open_label_ = open;
  quit_label_ = quit;
  EnsureShown();
}

bool TrayIcon::EnsureShown() {
  if (window_ == nullptr) {
    return false;
  }
  NOTIFYICONDATAW data = IconData(window_);
  data.uFlags = NIF_TIP | NIF_SHOWTIP;
  CopyText(tooltip_, data.szTip);
  // Fails when there is no icon to change.
  return ::Shell_NotifyIconW(NIM_MODIFY, &data) || Add();
}

bool TrayIcon::Add() {
  // The size can differ from last time: Windows also announces a new taskbar
  // when the scaling of the main display changes.
  const UINT dpi = ::GetDpiForWindow(window_);
  HICON icon = LoadAppIcon(SM_CXSMICON, SM_CYSMICON, dpi);
  if (icon != nullptr) {
    if (small_icon_ != nullptr) {
      ::DestroyIcon(small_icon_);
    }
    small_icon_ = icon;
  }

  NOTIFYICONDATAW data = IconData(window_);
  data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP;
  data.uCallbackMessage = kIconMessage;
  data.hIcon = small_icon_;
  CopyText(tooltip_, data.szTip);
  // A busy taskbar can add the icon and still report a timeout, so ask again
  // with a change before believing that it failed.
  if (!::Shell_NotifyIconW(NIM_ADD, &data) &&
      !::Shell_NotifyIconW(NIM_MODIFY, &data)) {
    return false;
  }
  data.uVersion = NOTIFYICON_VERSION_4;
  ::Shell_NotifyIconW(NIM_SETVERSION, &data);
  return true;
}

bool TrayIcon::Notify(const std::wstring& title, const std::wstring& text) {
  if (title.empty() || text.empty() || !EnsureShown()) {
    return false;
  }
  if (large_icon_ == nullptr) {
    large_icon_ =
        LoadAppIcon(SM_CXICON, SM_CYICON, ::GetDpiForWindow(window_));
  }
  NOTIFYICONDATAW data = IconData(window_);
  data.uFlags = NIF_INFO;
  data.dwInfoFlags = NIIF_RESPECT_QUIET_TIME;
  if (large_icon_ != nullptr) {
    data.dwInfoFlags |= NIIF_USER | NIIF_LARGE_ICON;
    data.hBalloonIcon = large_icon_;
  }
  CopyText(title, data.szInfoTitle);
  CopyText(text, data.szInfo);
  return ::Shell_NotifyIconW(NIM_MODIFY, &data) != FALSE;
}

void TrayIcon::ClearNotification() {
  if (window_ == nullptr) {
    return;
  }
  // An empty text removes what is showing.
  NOTIFYICONDATAW data = IconData(window_);
  data.uFlags = NIF_INFO;
  ::Shell_NotifyIconW(NIM_MODIFY, &data);
}

void TrayIcon::OnIconEvent(UINT event, POINT point) {
  switch (event) {
    case NIN_SELECT:     // Click.
    case NIN_KEYSELECT:  // Enter or Space.
    case NIN_BALLOONUSERCLICK:
      if (on_open_) {
        on_open_();
      }
      break;
    case WM_CONTEXTMENU:
      ShowMenu(point);
      // This object may be gone now.
      break;
  }
}

void TrayIcon::ShowMenu(POINT point) {
  HMENU menu = ::CreatePopupMenu();
  if (menu == nullptr) {
    return;
  }
  ::AppendMenuW(menu, MF_STRING, kCommandOpen, open_label_.c_str());
  ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  ::AppendMenuW(menu, MF_STRING, kCommandQuit, quit_label_.c_str());
  // What a click on the icon does, shown in bold.
  ::SetMenuDefaultItem(menu, kCommandOpen, FALSE);

  const HWND window = window_;
  // Without this, the menu would stay open when the user clicks elsewhere.
  ::SetForegroundWindow(window);
  const UINT align = ::GetSystemMetrics(SM_MENUDROPALIGNMENT) != 0
                         ? TPM_RIGHTALIGN
                         : TPM_LEFTALIGN;
  const UINT command = static_cast<UINT>(::TrackPopupMenuEx(
      menu, align | TPM_BOTTOMALIGN | TPM_RIGHTBUTTON | TPM_RETURNCMD, point.x,
      point.y, window, nullptr));
  // Messages were handled while the menu was open, so the app may be ending and
  // this object gone. Use local variables only.
  ::DestroyMenu(menu);
  // Lets the menu close properly when it is opened twice in a row.
  ::PostMessageW(window, WM_NULL, 0, 0);
  if (command != 0) {
    ::PostMessageW(window, kCommandMessage, command, 0);
  }
}

LRESULT CALLBACK TrayIcon::WndProc(HWND window, UINT message, WPARAM wparam,
                                   LPARAM lparam) noexcept {
  auto* tray = reinterpret_cast<TrayIcon*>(
      ::GetWindowLongPtrW(window, GWLP_USERDATA));
  if (tray == nullptr) {
    return ::DefWindowProcW(window, message, wparam, lparam);
  }
  if (message == tray->taskbar_created_ && message != 0) {
    tray->Add();
    return 0;
  }
  switch (message) {
    case kIconMessage:
      tray->OnIconEvent(LOWORD(lparam), {GET_X_LPARAM(wparam),
                                         GET_Y_LPARAM(wparam)});
      return 0;
    case kCommandMessage:
      if (wparam == kCommandOpen && tray->on_open_) {
        tray->on_open_();
      } else if (wparam == kCommandQuit && tray->on_quit_) {
        tray->on_quit_();
      }
      return 0;
    case WM_CLOSE:
      // Tools that ask every window of an app to close also ask this one. Only
      // the main window decides.
      return 0;
  }
  return ::DefWindowProcW(window, message, wparam, lparam);
}

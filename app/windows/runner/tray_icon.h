#ifndef RUNNER_TRAY_ICON_H_
#define RUNNER_TRAY_ICON_H_

#include <windows.h>

#include <functional>
#include <string>

// Way2Go's icon in the notification area, its menu, and notifications.
//
// Notifications go through the icon too (Windows shows them like any other),
// so they need no registration, Start menu shortcut or extra package.
//
// The icon belongs to a small window of its own that is never shown. That
// window takes the focus while the menu is open, so opening the menu does not
// bring Way2Go's main window to the front.
class TrayIcon {
 public:
  // |on_open| is called when the user picks the icon, Open or a notification,
  // |on_quit| when they pick Quit. Neither may delete this object.
  TrayIcon(std::function<void()> on_open, std::function<void()> on_quit);
  ~TrayIcon();

  TrayIcon(const TrayIcon&) = delete;
  TrayIcon& operator=(const TrayIcon&) = delete;

  // Sets the texts, and shows the icon if it is not there yet.
  void SetLabels(const std::wstring& tooltip, const std::wstring& open,
                 const std::wstring& quit);

  // Makes sure the icon is in the notification area. Returns false if Windows
  // did not take it, for example because File Explorer is not running.
  bool EnsureShown();

  // Shows a notification. Texts that are too long are cut off.
  bool Notify(const std::wstring& title, const std::wstring& text);

  // Takes back the last notification, once the user has opened Way2Go.
  void ClearNotification();

 private:
  static LRESULT CALLBACK WndProc(HWND window, UINT message, WPARAM wparam,
                                  LPARAM lparam) noexcept;

  // Adds the icon, with the size the notification area uses right now.
  bool Add();
  void OnIconEvent(UINT event, POINT point);

  // Shows the menu at |point| and waits for the user to pick or leave. This
  // object may be gone when it returns.
  void ShowMenu(POINT point);

  std::function<void()> on_open_;
  std::function<void()> on_quit_;
  std::wstring tooltip_;
  std::wstring open_label_;
  std::wstring quit_label_;

  HWND window_ = nullptr;
  HICON small_icon_ = nullptr;
  HICON large_icon_ = nullptr;

  // Sent to every window when File Explorer (re)starts, which forgets icons.
  UINT taskbar_created_ = 0;
};

#endif  // RUNNER_TRAY_ICON_H_

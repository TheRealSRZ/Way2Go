#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>
#include <string>

#include "drop_target.h"
#include "toasts.h"
#include "tray_icon.h"
#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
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

  // Accepts files dropped on the window and reports them to
  // lib/src/handoff.dart.
  void ListenForDrops();
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      drop_channel_;
  DropTarget* drop_target_ = nullptr;

  // Lets lib/src/desktop/desktop_shell.dart show and hide the window, show
  // notifications and decide what closing the window does.
  void ListenForDesktop();

  // Asks Dart what to do now that the user wants to close the window
  // ("closing") or picked Quit in the notification area ("quitting"). Ends the
  // app if nobody can answer.
  void AskToEnd(const char* method);

  // Ends the app soon, but not in the middle of a call from Flutter.
  void EndSoon();

  // Shows the window, restored if it was minimised, in front of others.
  void Open();

  // Hides the window. Minimises it instead if there is no icon in the
  // notification area to bring it back with.
  void Hide();

  // Whether the user is looking at this window or one of its dialogs.
  bool IsInFront();

  // Shows a notification, in whichever way works.
  bool Notify(const std::wstring& title, const std::wstring& text);

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      desktop_channel_;
  std::unique_ptr<TrayIcon> tray_;

  // Notifications. There whenever |tray_| is.
  std::unique_ptr<Toasts> toasts_;

  // Whether Dart has said that it wants to be asked before the window closes.
  bool dart_listens_ = false;
  // When Dart was asked and has not answered yet, in GetTickCount64 time.
  ULONGLONG asked_at_ = 0;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_

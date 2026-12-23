#ifndef RUNNER_TOASTS_H_
#define RUNNER_TOASTS_H_

#include <windows.h>

#include <memory>
#include <string>

// Way2Go's Windows notifications, one of them with a progress bar.
//
// Windows wants to know the name and icon of who sends a notification. Way2Go
// has no package, and the portable version no Start menu shortcut, so it puts
// both in the user's part of the registry each time it starts.
//
// Everything here can fail, for example where a policy or a damaged Windows
// turned notifications off. No failure gets out of this class.
class Toasts {
 public:
  // Clicking a notification posts |message| to |window|.
  Toasts(HWND window, UINT message);

  // Removes the progress notification. The others stay in the notification
  // center.
  ~Toasts();

  Toasts(const Toasts&) = delete;
  Toasts& operator=(const Toasts&) = delete;

  // Whether Windows takes notifications from Way2Go. If not, TrayIcon can still
  // show them.
  bool IsReady() const;

  // Shows a notification. Returns false if Windows did not take it.
  bool Show(const std::wstring& title, const std::wstring& text);

  // Shows the notification with the progress bar at |percent| or, if it is
  // there already, changes what it says without popping up again. Leaves it
  // away if the user removed it.
  bool ShowProgress(const std::wstring& title, const std::wstring& text,
                    int percent);

  // Removes the progress notification.
  void EndProgress();

  // Removes the notifications of Show, once the user has opened Way2Go.
  void Clear();

 private:
  // Keeps the Windows Runtime headers, which are huge, out of this file.
  struct State;
  std::unique_ptr<State> state_;
};

#endif  // RUNNER_TOASTS_H_

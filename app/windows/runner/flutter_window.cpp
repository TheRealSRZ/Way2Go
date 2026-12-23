#include "flutter_window.h"

#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>

#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "flutter/generated_plugin_registrant.h"
#include "single_instance.h"
#include "utils.h"

namespace {

// Posted to the main window to end the app.
constexpr UINT kEndMessage = WM_APP + 1;
// Posted to the main window when the user clicks a notification.
constexpr UINT kOpenMessage = WM_APP + 2;

// Closing again this soon is a double click or a held key, not a user whose
// first try had no effect.
constexpr ULONGLONG kSameTryMs = 500;

// The text |key| of the arguments of a method call, or an empty one.
std::wstring TextArgument(const flutter::EncodableValue* arguments,
                          const char* key) {
  const auto* map = arguments == nullptr
                        ? nullptr
                        : std::get_if<flutter::EncodableMap>(arguments);
  if (map == nullptr) {
    return std::wstring();
  }
  const auto found = map->find(flutter::EncodableValue(key));
  if (found == map->end()) {
    return std::wstring();
  }
  const auto* text = std::get_if<std::string>(&found->second);
  return text == nullptr ? std::wstring() : Utf16FromUtf8(*text);
}

// The number |key| of the arguments of a method call, or 0.
int NumberArgument(const flutter::EncodableValue* arguments, const char* key) {
  const auto* map = arguments == nullptr
                        ? nullptr
                        : std::get_if<flutter::EncodableMap>(arguments);
  if (map == nullptr) {
    return 0;
  }
  const auto found = map->find(flutter::EncodableValue(key));
  if (found == map->end()) {
    return 0;
  }
  const auto* number = std::get_if<int32_t>(&found->second);
  return number == nullptr ? 0 : *number;
}

// Whether |key| of the arguments of a method call is true.
bool FlagArgument(const flutter::EncodableValue* arguments, const char* key) {
  const auto* map = arguments == nullptr
                        ? nullptr
                        : std::get_if<flutter::EncodableMap>(arguments);
  if (map == nullptr) {
    return false;
  }
  const auto found = map->find(flutter::EncodableValue(key));
  if (found == map->end()) {
    return false;
  }
  const auto* flag = std::get_if<bool>(&found->second);
  return flag != nullptr && *flag;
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
  ListenForDrops();
  ListenForDesktop();

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::ListenForDrops() {
  drop_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "fyi.way2go.app/drop",
          &flutter::StandardMethodCodec::GetInstance());
  drop_target_ = DropTarget::Register(
      flutter_controller_->view()->GetNativeWindow(),
      [this](bool dragging) {
        drop_channel_->InvokeMethod(
            "dragging", std::make_unique<flutter::EncodableValue>(dragging));
      },
      [this](std::vector<std::string> paths) {
        flutter::EncodableList list;
        list.reserve(paths.size());
        for (std::string& path : paths) {
          list.emplace_back(std::move(path));
        }
        // File Explorer keeps the focus after a drop; the user goes on here.
        ::SetForegroundWindow(GetHandle());
        drop_channel_->InvokeMethod(
            "dropped",
            std::make_unique<flutter::EncodableValue>(std::move(list)));
      });
}

void FlutterWindow::ListenForDesktop() {
  desktop_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "fyi.way2go.app/desktop",
          &flutter::StandardMethodCodec::GetInstance());
  desktop_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const std::string& method = call.method_name();
        if (method == "start") {
          if (!tray_) {
            tray_ = std::make_unique<TrayIcon>(
                [this]() { Open(); }, [this]() { AskToEnd("quitting"); });
          }
          if (!toasts_) {
            toasts_ = std::make_unique<Toasts>(GetHandle(), kOpenMessage);
          }
          tray_->SetLabels(TextArgument(call.arguments(), "tooltip"),
                           TextArgument(call.arguments(), "open"),
                           TextArgument(call.arguments(), "quit"));
          dart_listens_ = true;
          result->Success();
        } else if (method == "stop") {
          dart_listens_ = false;
          // Nothing is left to bring a hidden window back with.
          if (!::IsWindowVisible(GetHandle())) {
            Open();
          }
          tray_ = nullptr;
          toasts_ = nullptr;
          result->Success();
        } else if (method == "show") {
          Open();
          result->Success();
        } else if (method == "hide") {
          Hide();
          result->Success();
        } else if (method == "quit") {
          EndSoon();
          result->Success();
        } else if (method == "notify") {
          const bool shown =
              (FlagArgument(call.arguments(), "evenInFront") ||
               !IsInFront()) &&
              Notify(TextArgument(call.arguments(), "title"),
                     TextArgument(call.arguments(), "text"));
          result->Success(flutter::EncodableValue(shown));
        } else if (method == "showProgress") {
          if (toasts_) {
            toasts_->ShowProgress(TextArgument(call.arguments(), "title"),
                                  TextArgument(call.arguments(), "text"),
                                  NumberArgument(call.arguments(), "percent"));
          }
          result->Success();
        } else if (method == "endProgress") {
          if (toasts_) {
            toasts_->EndProgress();
          }
          result->Success();
        } else {
          result->NotImplemented();
        }
      });
}

void FlutterWindow::AskToEnd(const char* method) {
  const ULONGLONG now = ::GetTickCount64();
  if (asked_at_ != 0 && now - asked_at_ < kSameTryMs) {
    return;
  }
  if (!dart_listens_ || asked_at_ != 0) {
    // The app is not up yet, or did not answer last time.
    EndSoon();
    return;
  }
  asked_at_ = now;
  desktop_channel_->InvokeMethod(
      method, nullptr,
      std::make_unique<flutter::MethodResultFunctions<flutter::EncodableValue>>(
          [this](const flutter::EncodableValue* answer) {
            asked_at_ = 0;
            const auto* text =
                answer == nullptr ? nullptr : std::get_if<std::string>(answer);
            if (text != nullptr && *text == "stay") {
              return;
            }
            if (text != nullptr && *text == "hide") {
              Hide();
              return;
            }
            EndSoon();
          },
          [this](const std::string&, const std::string&,
                 const flutter::EncodableValue*) { EndSoon(); },
          [this]() { EndSoon(); }));
}

void FlutterWindow::EndSoon() {
  if (GetHandle() != nullptr) {
    ::PostMessage(GetHandle(), kEndMessage, 0, 0);
  }
}

void FlutterWindow::Open() {
  const HWND window = GetHandle();
  if (window == nullptr) {
    return;
  }
  if (::IsIconic(window)) {
    // Also shows it if it is hidden, and maximised again if it was.
    ::ShowWindow(window, SW_RESTORE);
  } else if (!::IsWindowVisible(window)) {
    ::ShowWindow(window, SW_SHOW);
  }
  // Windows may refuse this for a window opened without a click, and then
  // flashes its taskbar button instead.
  ::SetForegroundWindow(window);
  if (tray_) {
    tray_->ClearNotification();
  }
  if (toasts_) {
    toasts_->Clear();
  }
}

bool FlutterWindow::Notify(const std::wstring& title,
                           const std::wstring& text) {
  return (toasts_ && toasts_->Show(title, text)) ||
         (tray_ && tray_->Notify(title, text));
}

void FlutterWindow::Hide() {
  if (tray_ && tray_->EnsureShown()) {
    ::ShowWindow(GetHandle(), SW_HIDE);
  } else {
    ::ShowWindow(GetHandle(), SW_MINIMIZE);
  }
}

bool FlutterWindow::IsInFront() {
  const HWND window = GetHandle();
  const HWND front = ::GetForegroundWindow();
  return front != nullptr && ::IsWindowVisible(window) && !::IsIconic(window) &&
         ::GetAncestor(front, GA_ROOTOWNER) == window;
}

void FlutterWindow::OnDestroy() {
  tray_ = nullptr;
  toasts_ = nullptr;
  dart_listens_ = false;
  desktop_channel_ = nullptr;
  if (drop_target_) {
    drop_target_->Revoke();
    drop_target_ = nullptr;
  }
  drop_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Before Flutter: its own handling of closing asks the app too, and would wait
  // forever for one that does not answer.
  switch (message) {
    case WM_CLOSE:
      AskToEnd("closing");
      return 0;
    case kEndMessage:
      ::DestroyWindow(hwnd);
      return 0;
    case kOpenMessage:
      Open();
      return 0;
    case WM_QUERYENDSESSION:
      // Signing out, or an installer that needs to replace Way2Go's files.
      return TRUE;
    case WM_ENDSESSION:
      // The installer waits for the app to end; hiding would block it.
      if (wparam != FALSE) {
        EndSoon();
      }
      return 0;
  }
  if (message == ShowWindowMessage() && message != 0) {
    // Way2Go was started again.
    Open();
    return kShowWindowDone;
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
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

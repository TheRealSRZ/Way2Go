#include "toasts.h"

#include <winrt/Windows.Data.Xml.Dom.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.UI.Notifications.h>

#include <algorithm>
#include <cwchar>

namespace {

namespace notifications = winrt::Windows::UI::Notifications;
using winrt::Windows::Data::Xml::Dom::XmlDocument;

// Who the notifications are from. Windows keeps the user's choices about
// notifications under this name, so never change it.
constexpr wchar_t kAppId[] = L"fyi.way2go.app";
constexpr wchar_t kAppKey[] =
    L"Software\\Classes\\AppUserModelId\\fyi.way2go.app";

// Relative to the folder of way2go.exe.
constexpr wchar_t kIcon[] =
    L"data\\flutter_assets\\assets\\brand\\4.0x\\logo.png";

constexpr wchar_t kNoticeGroup[] = L"notice";
constexpr wchar_t kProgressGroup[] = L"progress";
constexpr wchar_t kProgressTag[] = L"transfer";

constexpr wchar_t kNoticeXml[] =
    L"<toast><visual><binding template=\"ToastGeneric\">"
    L"<text/><text/>"
    L"</binding></visual></toast>";

// Only the parts in braces can change while the notification is there. It stays
// on screen for 25 seconds instead of 5, and makes no sound: the end of the
// transfer does.
constexpr wchar_t kProgressXml[] =
    L"<toast duration=\"long\"><visual><binding template=\"ToastGeneric\">"
    L"<text>{title}</text>"
    L"<progress value=\"{value}\" status=\"{status}\"/>"
    L"</binding></visual><audio silent=\"true\"/></toast>";

bool SetValue(HKEY key, const wchar_t* name, const std::wstring& value) {
  return ::RegSetValueExW(
             key, name, 0, REG_SZ,
             reinterpret_cast<const BYTE*>(value.c_str()),
             static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t))) ==
         ERROR_SUCCESS;
}

// The full path of the icon, or an empty one.
std::wstring IconPath() {
  std::wstring path(32768, L'\0');
  const DWORD length = ::GetModuleFileNameW(nullptr, path.data(),
                                            static_cast<DWORD>(path.size()));
  if (length == 0 || length >= path.size()) {
    return std::wstring();
  }
  path.resize(length);
  const size_t slash = path.find_last_of(L'\\');
  if (slash == std::wstring::npos) {
    return std::wstring();
  }
  path.resize(slash + 1);
  return path + kIcon;
}

// Tells Windows the name and icon of Way2Go. Each time, because the portable
// version may have moved.
bool RegisterApp() {
  HKEY key = nullptr;
  if (::RegCreateKeyExW(HKEY_CURRENT_USER, kAppKey, 0, nullptr, 0,
                        KEY_SET_VALUE, nullptr, &key,
                        nullptr) != ERROR_SUCCESS) {
    return false;
  }
  const bool named = SetValue(key, L"DisplayName", L"Way2Go");
  const std::wstring icon = IconPath();
  if (!icon.empty()) {
    SetValue(key, L"IconUri", icon);
  }
  ::RegCloseKey(key);
  return named;
}

}  // namespace

struct Toasts::State {
  HWND window = nullptr;
  UINT message = 0;
  notifications::ToastNotifier notifier{nullptr};
  // Numbers the notifications, so that one does not replace another.
  unsigned int shown = 0;
  bool has_progress = false;
  // Lets Windows tell a late change from the latest one.
  unsigned int sequence = 0;

  notifications::ToastNotification Make(const XmlDocument& content,
                                        const wchar_t* group,
                                        const std::wstring& tag) const {
    notifications::ToastNotification toast(content);
    toast.Group(group);
    toast.Tag(tag);
    // Nothing happens when one of these is clicked without Way2Go running.
    toast.ExpiresOnReboot(true);
    // Called on another thread, perhaps when this object is gone.
    toast.Activated([window = window, message = message](const auto&,
                                                         const auto&) {
      ::PostMessageW(window, message, 0, 0);
    });
    return toast;
  }

  void Remove(const wchar_t* group) const {
    try {
      notifications::ToastNotificationManager::History().RemoveGroup(group,
                                                                     kAppId);
    } catch (const winrt::hresult_error&) {
      // There is nothing to remove.
    }
  }
};

Toasts::Toasts(HWND window, UINT message) : state_(std::make_unique<State>()) {
  state_->window = window;
  state_->message = message;
  if (!RegisterApp()) {
    return;
  }
  try {
    state_->notifier =
        notifications::ToastNotificationManager::CreateToastNotifier(kAppId);
  } catch (const winrt::hresult_error&) {
    return;
  }
  // Left behind if Way2Go was ended during a transfer.
  state_->Remove(kProgressGroup);
}

Toasts::~Toasts() {
  EndProgress();
}

bool Toasts::IsReady() const {
  return state_->notifier != nullptr;
}

bool Toasts::Show(const std::wstring& title, const std::wstring& text) {
  if (!IsReady() || title.empty() || text.empty()) {
    return false;
  }
  try {
    XmlDocument content;
    content.LoadXml(kNoticeXml);
    // Not part of the XML above: the texts contain names other devices chose.
    const auto fields = content.GetElementsByTagName(L"text");
    fields.Item(0).InnerText(title);
    fields.Item(1).InnerText(text);
    state_->notifier.Show(state_->Make(content, kNoticeGroup,
                                       std::to_wstring(++state_->shown)));
    return true;
  } catch (const winrt::hresult_error&) {
    return false;
  }
}

bool Toasts::ShowProgress(const std::wstring& title, const std::wstring& text,
                          int percent) {
  if (!IsReady() || title.empty() || text.empty()) {
    return false;
  }
  percent = std::clamp(percent, 0, 100);
  wchar_t value[8] = {};
  ::swprintf_s(value, L"%d.%02d", percent / 100, percent % 100);
  try {
    notifications::NotificationData data;
    data.SequenceNumber(++state_->sequence);
    data.Values().Insert(L"title", title);
    data.Values().Insert(L"status", text);
    data.Values().Insert(L"value", value);
    if (state_->has_progress) {
      return state_->notifier.Update(data, kProgressTag, kProgressGroup) ==
             notifications::NotificationUpdateResult::Succeeded;
    }
    XmlDocument content;
    content.LoadXml(kProgressXml);
    const auto toast = state_->Make(content, kProgressGroup, kProgressTag);
    toast.Data(data);
    state_->notifier.Show(toast);
    state_->has_progress = true;
    return true;
  } catch (const winrt::hresult_error&) {
    return false;
  }
}

void Toasts::EndProgress() {
  if (!state_->has_progress) {
    return;
  }
  state_->has_progress = false;
  state_->Remove(kProgressGroup);
}

void Toasts::Clear() {
  if (IsReady() && state_->shown > 0) {
    state_->Remove(kNoticeGroup);
  }
}

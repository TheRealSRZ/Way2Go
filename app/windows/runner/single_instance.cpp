#include "single_instance.h"

#include "win32_window.h"

namespace {

// "Local\" means this sign-in session, so two people signed in to one PC do not
// get in each other's way. The installer looks for this name as well.
constexpr wchar_t kMutexName[] = L"Local\\fyi.way2go.app.running";

// How long to wait for a first copy that is still starting or already ending.
constexpr ULONGLONG kPatienceMs = 5000;
constexpr DWORD kRetryMs = 100;
constexpr UINT kAnswerTimeoutMs = 2000;

// Asks the first copy to show its window. Returns whether it did.
bool ShowFirstInstance() {
  HWND window = nullptr;
  while ((window = ::FindWindowExW(nullptr, window, kMainWindowClass,
                                   nullptr)) != nullptr) {
    // This process was just started by the user, so it may hand the right to
    // come to the front to the other one.
    DWORD process = 0;
    ::GetWindowThreadProcessId(window, &process);
    ::AllowSetForegroundWindow(process);
    DWORD_PTR answer = 0;
    if (::SendMessageTimeoutW(window, ShowWindowMessage(), 0, 0,
                              SMTO_ABORTIFHUNG, kAnswerTimeoutMs,
                              &answer) != 0 &&
        static_cast<LRESULT>(answer) == kShowWindowDone) {
      return true;
    }
  }
  return false;
}

}  // namespace

UINT ShowWindowMessage() {
  static const UINT message =
      ::RegisterWindowMessageW(L"fyi.way2go.app.ShowWindow");
  return message;
}

bool ClaimSingleInstance() {
  // Never closed: Windows does that when the process ends, and until then the
  // network port is taken too.
  const HANDLE mutex = ::CreateMutexW(nullptr, TRUE, kMutexName);
  const DWORD error = ::GetLastError();
  if (mutex != nullptr && error != ERROR_ALREADY_EXISTS) {
    return true;
  }
  if (mutex == nullptr && error != ERROR_ACCESS_DENIED) {
    // Something is wrong with this PC, but not a reason to refuse to start.
    return true;
  }

  const ULONGLONG start = ::GetTickCount64();
  do {
    if (ShowFirstInstance()) {
      if (mutex != nullptr) {
        ::CloseHandle(mutex);
      }
      return false;
    }
    if (mutex == nullptr) {
      ::Sleep(kRetryMs);
      continue;
    }
    // The first copy may just be ending, for example after Quit. Take over.
    const DWORD wait = ::WaitForSingleObject(mutex, kRetryMs);
    if (wait == WAIT_OBJECT_0 || wait == WAIT_ABANDONED) {
      return true;
    }
  } while (::GetTickCount64() - start < kPatienceMs);
  // The first copy does not answer. Start anyway: the app then explains that
  // another copy is in the way.
  return true;
}

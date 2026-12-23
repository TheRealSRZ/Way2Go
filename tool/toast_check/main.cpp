#include <windows.h>
#include <ole2.h>
#include <winrt/Windows.Data.Xml.Dom.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.UI.Notifications.h>
#include <cstdio>
#include <cstdlib>
#include "toasts.h"
namespace n = winrt::Windows::UI::Notifications;
static int List(const char* when) {
  int count = -1;
  try {
    auto all = n::ToastNotificationManager::History().GetHistory(L"fyi.way2go.app");
    count = static_cast<int>(all.Size());
    printf("%s: %d\n", when, count);
    for (auto const& t : all) {
      printf("  %ls/%ls %ls\n", t.Group().c_str(), t.Tag().c_str(), t.Content().GetXml().c_str());
    }
  } catch (winrt::hresult_error const& e) {
    printf("%s: error %08x %ls\n", when, static_cast<unsigned>(e.code()), e.message().c_str());
  }
  fflush(stdout);
  return count;
}
static void Wait(DWORD ms) {
  const ULONGLONG end = GetTickCount64() + ms;
  while (GetTickCount64() < end) {
    MSG m;
    while (PeekMessageW(&m, nullptr, 0, 0, PM_REMOVE)) DispatchMessageW(&m);
    Sleep(20);
  }
}
static void Shot(const char* name) {
  char cmd[300];
  sprintf_s(cmd, "powershell -NoProfile -ExecutionPolicy Bypass -File shot.ps1 %s", name);
  fflush(stdout);
  system(cmd);
}
int main() {
  OleInitialize(nullptr);
  HWND w = CreateWindowExW(0, L"STATIC", L"", WS_POPUP, 0, 0, 0, 0, nullptr, nullptr, nullptr, nullptr);
  {
    Toasts t(w, WM_APP + 2);
    printf("ready %d\n", t.IsReady());
    try {
      printf("setting %d\n", static_cast<int>(n::ToastNotificationManager::CreateToastNotifier(L"fyi.way2go.app").Setting()));
    } catch (winrt::hresult_error const& e) { printf("setting error %08x\n", static_cast<unsigned>(e.code())); }
    printf("progress %d\n", t.ShowProgress(L"Receiving from <Pixel & co>", L"3 files", 10));
    Wait(3000);
    int a = List("during");
    printf("update %d\n", t.ShowProgress(L"Receiving from <Pixel & co>", L"3 files", 62));
    Wait(1500);
    Shot("during");
    t.EndProgress();
    Wait(500);
    int b = List("ended");
    printf("show %d\n", t.Show(L"Received 3 files", L"From <Pixel & co>"));
    Wait(3000);
    int c = List("after");
    Shot("after");
    t.Clear();
    Wait(500);
    int d = List("cleared");
    printf("result %d %d %d %d (want 1 0 1 0)\n", a, b, c, d);
  }
  DestroyWindow(w);
  OleUninitialize();
  puts("clean exit");
  return 0;
}

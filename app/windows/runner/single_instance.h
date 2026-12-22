#ifndef RUNNER_SINGLE_INSTANCE_H_
#define RUNNER_SINGLE_INSTANCE_H_

#include <windows.h>

// Makes sure Way2Go runs only once for the signed-in user: two copies cannot
// share the network port, and the first may be hidden in the notification area.
//
// Returns true if this process should go on starting. Returns false if another
// copy was already running and has shown its window.
bool ClaimSingleInstance();

// The message a second copy sends to the first one's main window, which must
// show itself and return |kShowWindowDone|. It carries nothing else.
UINT ShowWindowMessage();
constexpr LRESULT kShowWindowDone = 0x5732;

#endif  // RUNNER_SINGLE_INSTANCE_H_

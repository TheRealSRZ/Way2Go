#ifndef RUNNER_DROP_TARGET_H_
#define RUNNER_DROP_TARGET_H_

#include <windows.h>

#include <ole2.h>

#include <functional>
#include <string>
#include <vector>

// Lets the user drop files and folders from File Explorer on a window.
//
// Only paths of real files and folders are accepted (CF_HDROP), always as a
// copy, so a drop never moves or changes the originals. Nothing is read here.
//
// COM owns the object: create it with |Register| and end it with |Revoke|.
class DropTarget : public IDropTarget {
 public:
  // Called with true when files are dragged over the window, and with false
  // when they leave it or are dropped.
  using DragCallback = std::function<void(bool)>;
  // Called with the UTF-8 paths that were dropped, never an empty list.
  using DropCallback = std::function<void(std::vector<std::string>)>;

  // Starts accepting drops on |window|. Needs OleInitialize on this thread.
  // Returns nullptr on failure.
  static DropTarget* Register(HWND window, DragCallback on_drag,
                              DropCallback on_drop);

  // Stops accepting drops. Call once, before the window is destroyed. The
  // object must not be used afterwards.
  void Revoke();

  DropTarget(const DropTarget&) = delete;
  DropTarget& operator=(const DropTarget&) = delete;

  // IUnknown:
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void** object) override;
  ULONG STDMETHODCALLTYPE AddRef() override;
  ULONG STDMETHODCALLTYPE Release() override;

  // IDropTarget:
  HRESULT STDMETHODCALLTYPE DragEnter(IDataObject* data, DWORD keys,
                                      POINTL point, DWORD* effect) override;
  HRESULT STDMETHODCALLTYPE DragOver(DWORD keys, POINTL point,
                                     DWORD* effect) override;
  HRESULT STDMETHODCALLTYPE DragLeave() override;
  HRESULT STDMETHODCALLTYPE Drop(IDataObject* data, DWORD keys, POINTL point,
                                 DWORD* effect) override;

 private:
  DropTarget(HWND window, DragCallback on_drag, DropCallback on_drop);
  virtual ~DropTarget() = default;

  // Tells the app about a change, once per change.
  void SetDragging(bool dragging);

  HWND window_;
  DragCallback on_drag_;
  DropCallback on_drop_;
  LONG references_ = 1;

  // Whether the current drag carries files that may be copied.
  bool accepts_ = false;
  bool dragging_ = false;
};

#endif  // RUNNER_DROP_TARGET_H_

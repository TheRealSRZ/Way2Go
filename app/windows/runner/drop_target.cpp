#include "drop_target.h"

#include <shellapi.h>

#include <utility>

#include "utils.h"

namespace {

// As many files as one transfer may hold.
constexpr UINT kMaxPaths = 10000;

FORMATETC FileListFormat() {
  return {CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
}

bool HasFiles(IDataObject* data) {
  FORMATETC format = FileListFormat();
  return data != nullptr && data->QueryGetData(&format) == S_OK;
}

std::vector<std::string> ReadPaths(IDataObject* data) {
  std::vector<std::string> paths;
  FORMATETC format = FileListFormat();
  STGMEDIUM medium = {};
  if (data == nullptr || FAILED(data->GetData(&format, &medium))) {
    return paths;
  }
  if (medium.tymed == TYMED_HGLOBAL && medium.hGlobal != nullptr) {
    HDROP drop = static_cast<HDROP>(medium.hGlobal);
    UINT count = ::DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
    if (count > kMaxPaths) {
      count = kMaxPaths;
    }
    for (UINT i = 0; i < count; ++i) {
      const UINT length = ::DragQueryFileW(drop, i, nullptr, 0);
      if (length == 0) {
        continue;
      }
      std::wstring path(length + 1, L'\0');
      if (::DragQueryFileW(drop, i, path.data(), length + 1) == 0) {
        continue;
      }
      std::string utf8 = Utf8FromUtf16(path.c_str());
      if (!utf8.empty()) {
        paths.push_back(std::move(utf8));
      }
    }
  }
  ::ReleaseStgMedium(&medium);
  return paths;
}

}  // namespace

DropTarget::DropTarget(HWND window, DragCallback on_drag, DropCallback on_drop)
    : window_(window),
      on_drag_(std::move(on_drag)),
      on_drop_(std::move(on_drop)) {}

DropTarget* DropTarget::Register(HWND window, DragCallback on_drag,
                                 DropCallback on_drop) {
  DropTarget* target =
      new DropTarget(window, std::move(on_drag), std::move(on_drop));
  if (FAILED(::RegisterDragDrop(window, target))) {
    target->Release();
    return nullptr;
  }
  return target;
}

void DropTarget::Revoke() {
  ::RevokeDragDrop(window_);
  // A drag in progress may keep the object alive for a moment longer.
  on_drag_ = nullptr;
  on_drop_ = nullptr;
  Release();
}

HRESULT DropTarget::QueryInterface(REFIID iid, void** object) {
  if (object == nullptr) {
    return E_POINTER;
  }
  if (iid == IID_IUnknown || iid == IID_IDropTarget) {
    *object = static_cast<IDropTarget*>(this);
    AddRef();
    return S_OK;
  }
  *object = nullptr;
  return E_NOINTERFACE;
}

ULONG DropTarget::AddRef() {
  return static_cast<ULONG>(::InterlockedIncrement(&references_));
}

ULONG DropTarget::Release() {
  const LONG left = ::InterlockedDecrement(&references_);
  if (left == 0) {
    delete this;
  }
  return static_cast<ULONG>(left);
}

HRESULT DropTarget::DragEnter(IDataObject* data, DWORD, POINTL,
                              DWORD* effect) {
  if (effect == nullptr) {
    return E_INVALIDARG;
  }
  accepts_ = (*effect & DROPEFFECT_COPY) != 0 && HasFiles(data);
  *effect = accepts_ ? DROPEFFECT_COPY : DROPEFFECT_NONE;
  SetDragging(accepts_);
  return S_OK;
}

HRESULT DropTarget::DragOver(DWORD, POINTL, DWORD* effect) {
  if (effect == nullptr) {
    return E_INVALIDARG;
  }
  *effect = accepts_ ? DROPEFFECT_COPY : DROPEFFECT_NONE;
  return S_OK;
}

HRESULT DropTarget::DragLeave() {
  accepts_ = false;
  SetDragging(false);
  return S_OK;
}

HRESULT DropTarget::Drop(IDataObject* data, DWORD, POINTL, DWORD* effect) {
  if (effect == nullptr) {
    return E_INVALIDARG;
  }
  std::vector<std::string> paths;
  if (accepts_) {
    paths = ReadPaths(data);
  }
  accepts_ = false;
  SetDragging(false);
  *effect = paths.empty() ? DROPEFFECT_NONE : DROPEFFECT_COPY;
  if (!paths.empty() && on_drop_) {
    on_drop_(std::move(paths));
  }
  return S_OK;
}

void DropTarget::SetDragging(bool dragging) {
  if (dragging == dragging_) {
    return;
  }
  dragging_ = dragging;
  if (on_drag_) {
    on_drag_(dragging);
  }
}

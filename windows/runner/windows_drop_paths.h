#ifndef CRISPCLOUD_WINDOWS_DROP_PATHS_H_
#define CRISPCLOUD_WINDOWS_DROP_PATHS_H_

#include <windows.h>

#include <ole2.h>
#include <shellapi.h>
#include <shlobj.h>

#include <optional>
#include <string>
#include <utility>
#include <vector>

namespace crisp_file_drag {
namespace detail {

// Validate the list's bounds before passing the shell-owned buffer to Win32.
template <typename Char>
std::optional<UINT> CountDropPaths(const BYTE *data, SIZE_T length) {
  constexpr UINT kMaxEntries = 200000; // Matches the Dart drop source limit.
  const auto *names = reinterpret_cast<const Char *>(data);
  const SIZE_T capacity = length / sizeof(Char);
  UINT count = 0;
  SIZE_T start = 0;
  for (SIZE_T i = 0; i < capacity; ++i) {
    if (names[i] != Char{})
      continue;
    if (i == start) {
      if (count == 0)
        return std::nullopt;
      return count;
    }
    if (++count > kMaxEntries)
      return std::nullopt;
    start = i + 1;
  }
  return std::nullopt;
}

inline std::optional<UINT> ValidateDropPayload(HGLOBAL memory) {
  const auto *data = static_cast<const BYTE *>(GlobalLock(memory));
  if (!data)
    return std::nullopt;
  const SIZE_T size = GlobalSize(memory);
  std::optional<UINT> count;
  if (size >= sizeof(DROPFILES)) {
    const auto *header = reinterpret_cast<const DROPFILES *>(data);
    const SIZE_T offset = header->pFiles;
    if (offset >= sizeof(DROPFILES) && offset < size) {
      if (!header->fWide) {
        count = CountDropPaths<char>(data + offset, size - offset);
      } else if (offset % alignof(wchar_t) == 0) {
        count = CountDropPaths<wchar_t>(data + offset, size - offset);
      }
    }
  }
  GlobalUnlock(memory);
  return count;
}

struct DropMedium {
  STGMEDIUM value = {};
  bool owns = false;
  ~DropMedium() {
    if (owns)
      ReleaseStgMedium(&value);
  }
};

} // namespace detail

// Return the complete ordered list or no list. A failing item never turns
// a multi-file operation into an upload of a silently shortened selection.
inline std::optional<std::vector<std::string>>
ReadWindowsDropPaths(IDataObject *object) {
  if (!object)
    return std::nullopt;
  FORMATETC format{CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
  detail::DropMedium medium;
  medium.owns = SUCCEEDED(object->GetData(&format, &medium.value));
  if (!medium.owns || medium.value.tymed != TYMED_HGLOBAL ||
      !medium.value.hGlobal) {
    return std::nullopt;
  }

  const auto expected = detail::ValidateDropPayload(medium.value.hGlobal);
  if (!expected)
    return std::nullopt;
  const auto drop = reinterpret_cast<HDROP>(medium.value.hGlobal);
  const UINT count = DragQueryFileW(drop, 0xffffffff, nullptr, 0);
  if (count != *expected)
    return std::nullopt;

  std::vector<std::string> paths;
  paths.reserve(count);
  for (UINT i = 0; i < count; ++i) {
    constexpr UINT kMaxWindowsPath = 32767;
    const UINT length = DragQueryFileW(drop, i, nullptr, 0);
    if (length == 0 || length > kMaxWindowsPath)
      return std::nullopt;
    std::wstring path(length + 1, L'\0');
    if (DragQueryFileW(drop, i, path.data(), length + 1) != length ||
        path[length] != L'\0' || path.find(L'\0') != length) {
      return std::nullopt;
    }

    const int size = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS,
                                         path.data(), static_cast<int>(length),
                                         nullptr, 0, nullptr, nullptr);
    if (size <= 0)
      return std::nullopt;
    std::string utf8(static_cast<std::string::size_type>(size), '\0');
    if (WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, path.data(),
                            static_cast<int>(length), utf8.data(), size,
                            nullptr, nullptr) != size) {
      return std::nullopt;
    }
    paths.push_back(std::move(utf8));
  }
  return paths;
}

} // namespace crisp_file_drag

#endif // CRISPCLOUD_WINDOWS_DROP_PATHS_H_

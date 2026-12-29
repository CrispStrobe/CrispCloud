# Flutter still owns plugin discovery and linking. Replace only the C++ input
# for its resolved Windows target, leaving the Flutter and pub trees intact.
function(crisp_patch_desktop_drop runner_dir)
  if(NOT TARGET desktop_drop_plugin)
    message(FATAL_ERROR "CrispCloud's Windows drop patch requires desktop_drop_plugin.")
  endif()

  get_target_property(plugin_dir desktop_drop_plugin SOURCE_DIR)
  get_target_property(plugin_sources desktop_drop_plugin SOURCES)
  if(NOT plugin_sources STREQUAL "desktop_drop_plugin.cpp")
    message(FATAL_ERROR "The desktop_drop target changed. Review the Windows drop patch.")
  endif()

  set(upstream "${plugin_dir}/desktop_drop_plugin.cpp")
  set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${upstream}")
  file(READ "${upstream}" source)
  string(REPLACE "\r\n" "\n" source "${source}")
  # This is the exact source layout the patch was reviewed against.
  string(SHA256 digest "${source}")
  if(NOT digest STREQUAL "3c30e832a5a17ca182d085ea5322ffab6290dc0c56a0d166c0c5c6b225691f89")
    message(FATAL_ERROR "The desktop_drop Windows source changed. Review the inbound drop patch.")
  endif()

  string(REPLACE "#include <windows.h>" "#include \"windows_drop_paths.h\"" source "${source}")
  string(FIND "${source}" "    std::string ws2s(" convert_begin)
  string(FIND "${source}" "    class DesktopDropTarget :" convert_end)
  string(SUBSTRING "${source}" 0 "${convert_begin}" before_convert)
  string(SUBSTRING "${source}" "${convert_end}" -1 after_convert)
  set(source "${before_convert}${after_convert}")

  # This receiver copies files. Do not let OLE report a successful move.
  foreach(method IN ITEMS
      "DragEnter(IDataObject *pDataObj, DWORD grfKeyState, POINTL pt, DWORD *pdwEffect)"
      "DragOver(DWORD grfKeyState, POINTL pt, DWORD *pdwEffect)")
    set(signature "    HRESULT DesktopDropTarget::${method} {")
    string(REPLACE "${signature}" "${signature}
        if (pdwEffect) *pdwEffect &= DROPEFFECT_COPY;"
      source "${source}")
  endforeach()

  string(FIND "${source}" "    HRESULT DesktopDropTarget::Drop(" drop_begin)
  string(FIND "${source}" "    HRESULT DesktopDropTarget::QueryInterface(" drop_end)
  string(SUBSTRING "${source}" 0 "${drop_begin}" before_drop)
  string(SUBSTRING "${source}" "${drop_end}" -1 after_drop)
  set(drop [=[
    HRESULT DesktopDropTarget::Drop(IDataObject* object, DWORD, POINTL, DWORD* effect) {
        if (!effect) return DragLeave();
        const bool copy_allowed = (*effect & DROPEFFECT_COPY) != 0;
        *effect = DROPEFFECT_NONE;
        if (!copy_allowed) return DragLeave();
        auto paths = crisp_file_drag::ReadWindowsDropPaths(object);
        if (!paths) return DragLeave();

        flutter::EncodableList files;
        files.reserve(paths->size());
        for (auto& path : *paths) {
            files.emplace_back(std::move(path));
        }
        channel_->InvokeMethod("performOperation",
                               std::make_unique<flutter::EncodableValue>(std::move(files)));
        *effect = DROPEFFECT_COPY;
        return S_OK;
    }

]=])
  set(patched_source "${before_drop}${drop}${after_drop}")
  set(generated "${CMAKE_CURRENT_BINARY_DIR}/patched-desktop-drop/desktop_drop_plugin.cpp")
  set(previous_source "")
  if(EXISTS "${generated}")
    file(READ "${generated}" previous_source)
  endif()
  if(NOT previous_source STREQUAL patched_source)
    file(WRITE "${generated}" "${patched_source}")
  endif()

  set_property(TARGET desktop_drop_plugin PROPERTY SOURCES "${generated}")
  target_include_directories(desktop_drop_plugin PRIVATE
    "${plugin_dir}"
    "${runner_dir}")
  target_link_libraries(desktop_drop_plugin PRIVATE shell32 ole32)
endfunction()

#include "flutter_window.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <shobjidl.h>
#include <windows.h>

#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "flutter/generated_plugin_registrant.h"

#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "shell32.lib")

namespace {

std::string Utf16ToUtf8(const std::wstring& w) {
  if (w.empty()) return std::string();
  const int size = WideCharToMultiByte(CP_UTF8, 0, w.data(),
                                       static_cast<int>(w.size()), nullptr, 0,
                                       nullptr, nullptr);
  std::string out(static_cast<size_t>(size), '\0');
  WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()),
                      out.data(), size, nullptr, nullptr);
  return out;
}

// 打开系统文件/文件夹选择对话框；取消或失败返回 std::nullopt。
std::optional<std::string> PickWithDialog(HWND hwnd, bool pick_folder,
                                          const COMDLG_FILTERSPEC* filters,
                                          UINT filter_count) {
  std::optional<std::string> result;
  const HRESULT init_hr =
      CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
  const bool did_init = SUCCEEDED(init_hr);

  IFileOpenDialog* dialog = nullptr;
  HRESULT hr = CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_ALL,
                                IID_IFileOpenDialog,
                                reinterpret_cast<void**>(&dialog));
  if (SUCCEEDED(hr) && dialog != nullptr) {
    DWORD options = 0;
    dialog->GetOptions(&options);
    options |= FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST | FOS_FILEMUSTEXIST;
    if (pick_folder) {
      options |= FOS_PICKFOLDERS;
    }
    dialog->SetOptions(options);
    if (!pick_folder && filters != nullptr && filter_count > 0) {
      dialog->SetFileTypes(filter_count, filters);
    }
    hr = dialog->Show(hwnd);
    if (SUCCEEDED(hr)) {
      IShellItem* item = nullptr;
      if (SUCCEEDED(dialog->GetResult(&item)) && item != nullptr) {
        PWSTR path = nullptr;
        if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &path)) &&
            path != nullptr) {
          result = Utf16ToUtf8(path);
          CoTaskMemFree(path);
        }
        item->Release();
      }
    }
    dialog->Release();
  }
  if (did_init) {
    CoUninitialize();
  }
  return result;
}

// 多选文件对话框（“添加文件和文件夹”）。Windows 的 IFileOpenDialog 不能在同一个
// 对话框里同时选择文件和文件夹，这里只多选文件；文件夹由“添加文件夹”按钮选择。
std::optional<std::vector<std::string>> PickMultiple(
    HWND hwnd, const COMDLG_FILTERSPEC* filters, UINT filter_count) {
  std::optional<std::vector<std::string>> result;
  const HRESULT init_hr =
      CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
  const bool did_init = SUCCEEDED(init_hr);

  IFileOpenDialog* dialog = nullptr;
  HRESULT hr = CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_ALL,
                                IID_IFileOpenDialog,
                                reinterpret_cast<void**>(&dialog));
  if (SUCCEEDED(hr) && dialog != nullptr) {
    DWORD options = 0;
    dialog->GetOptions(&options);
    options |= FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST | FOS_FILEMUSTEXIST |
               FOS_ALLOWMULTISELECT;
    dialog->SetOptions(options);
    if (filters != nullptr && filter_count > 0) {
      dialog->SetFileTypes(filter_count, filters);
    }
    hr = dialog->Show(hwnd);
    if (SUCCEEDED(hr)) {
      IShellItemArray* items = nullptr;
      if (SUCCEEDED(dialog->GetResults(&items)) && items != nullptr) {
        DWORD count = 0;
        items->GetCount(&count);
        std::vector<std::string> paths;
        for (DWORD i = 0; i < count; ++i) {
          IShellItem* item = nullptr;
          if (SUCCEEDED(items->GetItemAt(i, &item)) && item != nullptr) {
            PWSTR path = nullptr;
            if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &path)) &&
                path != nullptr) {
              paths.push_back(Utf16ToUtf8(path));
              CoTaskMemFree(path);
            }
            item->Release();
          }
        }
        if (!paths.empty()) result = paths;
        items->Release();
      }
    }
    dialog->Release();
  }
  if (did_init) {
    CoUninitialize();
  }
  return result;
}

void RegisterMp3TagChannel(flutter::FlutterEngine* engine, HWND hwnd) {
  auto channel =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          engine->messenger(), "mp3tag/folder",
          &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(
      [hwnd](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "pickFolder") {
          auto path = PickWithDialog(hwnd, true, nullptr, 0);
          if (path.has_value()) {
            result->Success(flutter::EncodableValue(path.value()));
          } else {
            result->Success(flutter::EncodableValue());
          }
        } else if (call.method_name() == "pickItems") {
          static const COMDLG_FILTERSPEC kAudio[] = {
              {L"音频文件", L"*.mp3;*.mp4;*.m4a;*.flac;*.ape;*.wav;*.aac"},
              {L"所有文件", L"*.*"},
          };
          auto paths = PickMultiple(hwnd, kAudio, 2);
          if (paths.has_value()) {
            flutter::EncodableList list;
            for (const auto& p : paths.value()) {
              list.push_back(flutter::EncodableValue(p));
            }
            result->Success(flutter::EncodableValue(list));
          } else {
            result->Success(flutter::EncodableValue());
          }
        } else if (call.method_name() == "pickImage") {
          static const COMDLG_FILTERSPEC kImages[] = {
              {L"图片 (JPEG / PNG)", L"*.jpg;*.jpeg;*.png"},
          };
          auto path = PickWithDialog(hwnd, false, kImages, 1);
          if (path.has_value()) {
            result->Success(flutter::EncodableValue(path.value()));
          } else {
            result->Success(flutter::EncodableValue());
          }
        } else {
          result->NotImplemented();
        }
      });
  // 通道生命周期与引擎一致（应用关闭时随进程结束）。
  channel.release();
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
  RegisterMp3TagChannel(flutter_controller_->engine(), GetHandle());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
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

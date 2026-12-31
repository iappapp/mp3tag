import Cocoa
import FlutterMacOS
import UniformTypeIdentifiers

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    // 无标题栏外观：内容延伸到标题栏区域，只保留红绿灯按钮，背景由 Flutter 自绘。
    self.styleMask.insert(.fullSizeContentView)
    self.titlebarAppearsTransparent = true
    self.titleVisibility = .hidden
    if #available(macOS 11.0, *) {
      self.titlebarSeparatorStyle = .none
    }

    // 默认窗口略大一些，让“左侧表单 + 右侧列表”双栏都有足够空间。
    if let visible = (self.screen ?? NSScreen.main)?.visibleFrame {
      let w = min(1120, visible.width - 40)
      let h = min(720, visible.height - 40)
      let rect = NSRect(
        x: visible.midX - w / 2, y: visible.midY - h / 2,
        width: w, height: h)
      self.setFrame(rect, display: true)
      self.minSize = NSSize(width: 720, height: 480)
    }

    RegisterGeneratedPlugins(registry: flutterViewController)

    let messenger = flutterViewController.engine.binaryMessenger
    let channel = FlutterMethodChannel(
      name: "mp3tag/folder", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "pickFolder":
        self?.pickFolder(result: result)
      case "pickItems":
        self?.pickItems(result: result)
      case "pickImage":
        self?.pickImage(result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let windowChannel = FlutterMethodChannel(
      name: "mp3tag/window", binaryMessenger: messenger)
    windowChannel.setMethodCallHandler { [weak self] call, result in
      if call.method == "drag" {
        if let event = NSApp.currentEvent {
          self?.performDrag(with: event)
          result(nil)
        } else {
          result(FlutterMethodNotImplemented)
        }
      } else {
        result(FlutterMethodNotImplemented)
      }
    }

    super.awakeFromNib()
  }

  private func pickFolder(result: @escaping FlutterResult) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.canCreateDirectories = false
    panel.prompt = "选择"
    panel.message = "选择包含音乐文件的文件夹"
    panel.beginSheetModal(for: self) { response in
      if response == .OK, let url = panel.url {
        result(url.path)
      } else {
        result(nil)
      }
    }
  }

  private func pickItems(result: @escaping FlutterResult) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = true
    panel.allowsMultipleSelection = true
    panel.canCreateDirectories = false
    panel.prompt = "添加"
    panel.message = "选择音乐文件或文件夹"
    panel.beginSheetModal(for: self) { response in
      if response == .OK {
        result(panel.urls.map { $0.path })
      } else {
        result(nil)
      }
    }
  }

  private func pickImage(result: @escaping FlutterResult) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = false
    panel.canChooseFiles = true
    panel.allowsMultipleSelection = false
    if #available(macOS 11.0, *) {
      panel.allowedContentTypes = [UTType.png, UTType.jpeg]
    } else {
      panel.allowedFileTypes = ["png", "jpg", "jpeg"]
    }
    panel.prompt = "选择"
    panel.message = "选择封面图片（JPEG / PNG）"
    panel.beginSheetModal(for: self) { response in
      if response == .OK, let url = panel.url {
        result(url.path)
      } else {
        result(nil)
      }
    }
  }
}

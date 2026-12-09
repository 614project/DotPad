import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var windowChannel: FlutterMethodChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    // DotPad: "dotpad/window". With the title bar hidden the content fills the window and the traffic lights
    // stay over the app's header.
    let channel = FlutterMethodChannel(
      name: "dotpad/window", binaryMessenger: flutterViewController.engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "setTitleBarHidden":
        let hidden = (call.arguments as? Bool) ?? true
        self.setTitleBarHidden(hidden)
        result(hidden)
      case "isMaximized":
        result(self.isZoomed)
      case "startDrag":
        if let event = self.currentEvent ?? NSApp.currentEvent {
          self.performDrag(with: event)
        }
        result(nil)
      case "toggleMaximize":
        self.zoom(nil)
        result(nil)
      case "minimize":
        self.miniaturize(nil)
        result(nil)
      case "close":
        self.performClose(nil)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    windowChannel = channel

    super.awakeFromNib()
  }

  private func setTitleBarHidden(_ hidden: Bool) {
    if hidden {
      styleMask.insert(.fullSizeContentView)
      titleVisibility = .hidden
      titlebarAppearsTransparent = true
    } else {
      styleMask.remove(.fullSizeContentView)
      titleVisibility = .visible
      titlebarAppearsTransparent = false
    }
  }
}

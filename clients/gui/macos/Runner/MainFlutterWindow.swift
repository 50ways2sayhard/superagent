import Cocoa
import Darwin
import FlutterMacOS
import UniformTypeIdentifiers
import UserNotifications
import WebKit

class MainFlutterWindow: NSWindow {
  private var directoryPickerChannel: FlutterMethodChannel?
  private var pasteboardChannel: FlutterMethodChannel?
  private var appLifecycleChannel: FlutterMethodChannel?
  private var systemFontsChannel: FlutterMethodChannel?
  private var windowDragChannel: FlutterMethodChannel?
  private var notificationsChannel: FlutterMethodChannel?
  private var deepLinksChannel: FlutterMethodChannel?
  private var titlebarMouseTarget: NSView?
  private var rightTitlebarMouseTarget: NSView?
  private var lastLeftMouseEvent: NSEvent?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    let previewRegistrar = flutterViewController.registrar(forPlugin: "SuperAgentPreviewWebView")
    let previewFactory = PreviewWebViewFactory(messenger: previewRegistrar.messenger)
    previewRegistrar.register(previewFactory, withId: "superagent/preview_webview")

    let channel = FlutterMethodChannel(
      name: "superagent/directory_picker",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      let args = call.arguments as? [String: Any]
      let initialDirectory = args?["initialDirectory"] as? String
      let prompt = args?["prompt"] as? String
      let imagesOnly = (args?["imagesOnly"] as? Bool) ?? false

      switch call.method {
      case "pickDirectory":
        self?.presentOpenPanel(
          chooseDirectories: true,
          initialDirectory: initialDirectory,
          prompt: prompt,
          result: result
        )
      case "pickFile":
        self?.presentOpenPanel(
          chooseDirectories: false,
          initialDirectory: initialDirectory,
          prompt: prompt,
          imagesOnly: imagesOnly,
          result: result
        )
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.directoryPickerChannel = channel

    let pasteboard = FlutterMethodChannel(
      name: "superagent/pasteboard",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    pasteboard.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "readImages":
        result(self?.readPasteboardImages() ?? [])
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.pasteboardChannel = pasteboard

    let systemFonts = FlutterMethodChannel(
      name: "superagent/system_fonts",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    systemFonts.setMethodCallHandler { call, result in
      switch call.method {
      case "listMonospaceFonts":
        result(listMonospaceFontFamilies())
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.systemFontsChannel = systemFonts

    let lifecycle = FlutterMethodChannel(
      name: "superagent/app_lifecycle",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    lifecycle.setMethodCallHandler { [weak self] call, result in
      let args = call.arguments as? [String: Any]
      switch call.method {
      case "setManagedHubQuitPolicy":
        let stopOnQuit = (args?["stopOnQuit"] as? Bool) ?? false
        let pidValue = (args?["pid"] as? Int) ?? 0
        let pidFile = args?["pidFile"] as? String
        if let appDelegate = NSApp.delegate as? AppDelegate {
          appDelegate.stopManagedHubOnQuit = stopOnQuit
          appDelegate.managedHubPid = Int32(pidValue)
          appDelegate.managedHubPidFile = pidFile
        }
        result(nil)
      case "revealInFinder":
        guard let rawPath = args?["path"] as? String,
              !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let window = self
        else {
          result(false)
          return
        }
        let expanded = window.expandHomePath(rawPath.trimmingCharacters(in: .whitespacesAndNewlines))
        let url = URL(fileURLWithPath: expanded)
        NSWorkspace.shared.activateFileViewerSelecting([url])
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.appLifecycleChannel = lifecycle

    let windowDrag = FlutterMethodChannel(
      name: "superagent/window_drag",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    windowDrag.setMethodCallHandler { [weak self] call, result in
      guard let window = self else {
        result(nil)
        return
      }
      switch call.method {
      case "startDrag":
        if let event = MainFlutterWindow.resolveLeftMouseDragEvent(
          lastLeftMouseEvent: window.lastLeftMouseEvent,
          currentEvent: NSApp.currentEvent,
          windowNumber: window.windowNumber
        ) {
          let activeTarget = window.titlebarMouseTarget
            ?? window.contentViewHitTest(event.locationInWindow)
          window.titlebarMouseTarget = nil
          window.lastLeftMouseEvent = nil
          window.performDrag(with: event)
          // `performDrag(with:)` runs a modal tracking loop that consumes the
          // real `.leftMouseUp`. Synthesize a matching mouse-up so Flutter
          // releases the pressed pointer cleanly instead of sticking.
          if let target = activeTarget,
             let upEvent = MainFlutterWindow.synthesizedLeftMouseUp(
               matching: event,
               location: window.mouseLocationOutsideOfEventStream,
               windowNumber: window.windowNumber
             ) {
            target.mouseUp(with: upEvent)
          }
        }
        result(nil)
      case "toggleZoom":
        window.performZoom(nil)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.windowDragChannel = windowDrag

    let notifications = FlutterMethodChannel(
      name: "superagent/notifications",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    notifications.setMethodCallHandler { [weak self] call, result in
      guard let window = self else {
        result(nil)
        return
      }
      let args = call.arguments as? [String: Any]
      switch call.method {
      case "getPermissionStatus":
        window.getNotificationPermissionStatus(result: result)
      case "requestPermission":
        window.requestNotificationPermission(result: result)
      case "showNotification":
        window.showNativeNotification(args: args ?? [:], result: result)
      case "setDockBadge":
        let count = (args?["count"] as? Int) ?? 0
        DispatchQueue.main.async {
          NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
          NSApp.dockTile.display()
          result(nil)
        }
      case "removeDeliveredNotifications":
        let ids = (args?["ids"] as? [String]) ?? []
        window.removeDeliveredNativeNotifications(ids: ids, result: result)
      case "openSystemSettings":
        window.openNotificationSystemSettings(result: result)
      case "consumePendingNotificationClick":
        if let appDelegate = NSApp.delegate as? AppDelegate {
          result(appDelegate.consumePendingNotificationClick())
        } else {
          result(nil)
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.notificationsChannel = notifications
    if let appDelegate = NSApp.delegate as? AppDelegate {
      appDelegate.notificationsChannel = notifications
    }

    let deepLinks = FlutterMethodChannel(
      name: "superagent/deep_links",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    deepLinks.setMethodCallHandler { call, result in
      switch call.method {
      case "consumePendingDeepLinks":
        if let appDelegate = NSApp.delegate as? AppDelegate {
          result(appDelegate.consumePendingDeepLinks())
        } else {
          result([String]())
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.deepLinksChannel = deepLinks
    if let appDelegate = NSApp.delegate as? AppDelegate {
      appDelegate.deepLinksChannel = deepLinks
    }

    // Immersive transparent titlebar: the Flutter chrome band extends to the
    // very top edge of the window, with the traffic lights floating over the
    // sidebar / center-stage header (insets are handled in Dart).
    self.styleMask.insert(.fullSizeContentView)
    self.titleVisibility = .hidden
    self.titlebarAppearsTransparent = true
    self.isMovableByWindowBackground = false
    if #available(macOS 11.0, *) {
      let toolbar = NSToolbar(identifier: NSToolbar.Identifier("SuperAgentUnifiedToolbar"))
      toolbar.showsBaselineSeparator = false
      toolbar.allowsUserCustomization = false
      self.toolbar = toolbar
      self.toolbarStyle = .unified
    }

    super.awakeFromNib()
  }

  override func resignKey() {
    super.resignKey()
    self.titlebarMouseTarget = nil
    self.rightTitlebarMouseTarget = nil
    self.lastLeftMouseEvent = nil
  }

  /// With `.fullSizeContentView` + a `.unified` `NSToolbar`, AppKit places a
  /// 52pt `NSTitlebarContainerView` (`NSTitlebarView` + `NSToolbarView`) above
  /// `contentView` in `NSThemeFrame`, swallowing clicks over our top Flutter
  /// chrome bar. Forward mouse events inside that band directly to `contentView`
  /// while leaving the traffic lights, window resize borders, sheets, and
  /// fullscreen mode to AppKit.
  override func sendEvent(_ event: NSEvent) {
    switch event.type {
    case .leftMouseDown:
      if isInTitlebarContentArea(event.locationInWindow),
         let target = contentViewHitTest(event.locationInWindow) {
        if !self.isKeyWindow && !event.modifierFlags.contains(.command) {
          self.makeKeyAndOrderFront(nil)
        }
        self.titlebarMouseTarget = target
        self.lastLeftMouseEvent = event
        target.mouseDown(with: event)
        return
      }
      self.titlebarMouseTarget = nil
      self.lastLeftMouseEvent = event

    case .leftMouseDragged:
      self.lastLeftMouseEvent = event
      if let target = self.titlebarMouseTarget {
        target.mouseDragged(with: event)
        return
      }

    case .leftMouseUp:
      self.lastLeftMouseEvent = nil
      if let target = self.titlebarMouseTarget {
        self.titlebarMouseTarget = nil
        target.mouseUp(with: event)
        return
      }

    case .rightMouseDown:
      if isInTitlebarContentArea(event.locationInWindow),
         let target = contentViewHitTest(event.locationInWindow) {
        self.rightTitlebarMouseTarget = target
        target.rightMouseDown(with: event)
        return
      }
      self.rightTitlebarMouseTarget = nil

    case .rightMouseDragged:
      if let target = self.rightTitlebarMouseTarget {
        target.rightMouseDragged(with: event)
        return
      }

    case .rightMouseUp:
      if let target = self.rightTitlebarMouseTarget {
        self.rightTitlebarMouseTarget = nil
        target.rightMouseUp(with: event)
        return
      }

    case .scrollWheel:
      if isInTitlebarContentArea(event.locationInWindow),
         let target = contentViewHitTest(event.locationInWindow) {
        target.scrollWheel(with: event)
        return
      }

    default:
      break
    }

    super.sendEvent(event)
  }

  /// Returns an event safe for `NSWindow.performDrag(with:)` and
  /// `NSEvent.eventNumber`: only `.leftMouseDown` or `.leftMouseDragged`
  /// belonging to `windowNumber`. Rejects `.scrollWheel`, `.mouseMoved`,
  /// `.leftMouseUp`, `.keyDown`, `.appKitDefined`, etc., where AppKit
  /// asserts inside `-[NSEvent eventNumber]`.
  static func resolveLeftMouseDragEvent(
    lastLeftMouseEvent: NSEvent?,
    currentEvent: NSEvent?,
    windowNumber: Int
  ) -> NSEvent? {
    let candidates = [lastLeftMouseEvent, currentEvent].compactMap { $0 }
    return candidates.first { event in
      (event.type == .leftMouseDown || event.type == .leftMouseDragged)
        && event.windowNumber == windowNumber
    }
  }

  /// Synthesizes a `.leftMouseUp` matching an active left-mouse drag event so
  /// Flutter releases its pressed pointer after `performDrag(with:)` completes.
  static func synthesizedLeftMouseUp(
    matching event: NSEvent,
    location: NSPoint,
    windowNumber: Int
  ) -> NSEvent? {
    guard event.type == .leftMouseDown || event.type == .leftMouseDragged else {
      return nil
    }
    return NSEvent.mouseEvent(
      with: .leftMouseUp,
      location: location,
      modifierFlags: event.modifierFlags,
      timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: windowNumber,
      context: nil,
      eventNumber: event.eventNumber,
      clickCount: 1,
      pressure: 0
    )
  }

  private func contentViewHitTest(_ pointInWindow: NSPoint) -> NSView? {
    guard let contentView = self.contentView else { return nil }
    let pointInSuperview = contentView.superview?.convert(pointInWindow, from: nil) ?? pointInWindow
    return contentView.hitTest(pointInSuperview)
  }

  private func isInTitlebarContentArea(_ pointInWindow: NSPoint) -> Bool {
    guard self.attachedSheet == nil,
          !self.styleMask.contains(.fullScreen)
    else {
      return false
    }

    let width = self.frame.width
    let height = self.frame.height
    let titlebarBottomY = self.contentLayoutRect.maxY
    let resizeEdgeInset: CGFloat = 4.0

    guard titlebarBottomY < height,
          pointInWindow.y >= titlebarBottomY,
          pointInWindow.y <= height - resizeEdgeInset,
          pointInWindow.x >= resizeEdgeInset,
          pointInWindow.x <= width - resizeEdgeInset
    else {
      return false
    }

    // Preserve native hit-testing for macOS traffic light buttons (plus a
    // small margin covering the narrow gaps between them).
    var trafficLightsRect = NSRect.null
    for buttonType: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
      guard let button = self.standardWindowButton(buttonType), !button.isHidden else {
        continue
      }
      let buttonRect = button.convert(button.bounds, to: nil)
      trafficLightsRect = trafficLightsRect.union(buttonRect)
    }
    if !trafficLightsRect.isNull,
       trafficLightsRect.insetBy(dx: -4.0, dy: -4.0).contains(pointInWindow) {
      return false
    }

    return true
  }

  // Images on the general pasteboard: raw bytes of copied image files (png/jpg/gif/webp) or, for
  // in-memory images (screenshots, browser copies), a PNG encoding of the bitmap.
  private func readPasteboardImages() -> [[String: Any]] {
    let pb = NSPasteboard.general
    var out: [[String: Any]] = []
    var seenData = Set<Data>()

    // Image files copied in Finder arrive as file URLs — reading the bytes keeps the original encoding.
    if let urls = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
      let imageExts: Set<String> = ["png", "jpg", "jpeg", "gif", "webp"]
      for url in urls where url.isFileURL && imageExts.contains(url.pathExtension.lowercased()) {
        if let data = try? Data(contentsOf: url), seenData.insert(data).inserted {
          let ext = url.pathExtension.lowercased() == "jpg" ? "jpeg" : url.pathExtension.lowercased()
          out.append(["bytes": FlutterStandardTypedData(bytes: data), "mimeType": "image/\(ext)"])
        }
      }
    }
    if !out.isEmpty { return out }

    if let images = pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage] {
      for image in images {
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { continue }
        if seenData.insert(png).inserted {
          out.append(["bytes": FlutterStandardTypedData(bytes: png), "mimeType": "image/png"])
        }
      }
    }
    return out
  }

  private func presentOpenPanel(
    chooseDirectories: Bool,
    initialDirectory: String?,
    prompt: String?,
    imagesOnly: Bool = false,
    result: @escaping FlutterResult
  ) {
    DispatchQueue.main.async { [weak self] in
      guard let window = self, window.attachedSheet == nil else {
        result(nil)
        return
      }
      let panel = NSOpenPanel()
      panel.canChooseFiles = !chooseDirectories
      panel.canChooseDirectories = chooseDirectories
      panel.allowsMultipleSelection = false
      panel.canCreateDirectories = chooseDirectories
      panel.resolvesAliases = true
      if !chooseDirectories && imagesOnly {
        if #available(macOS 11.0, *) {
          panel.allowedContentTypes = [.image]
        } else {
          panel.allowedFileTypes = ["png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "bmp"]
        }
      }
      if let prompt = prompt?.trimmingCharacters(in: .whitespacesAndNewlines),
         !prompt.isEmpty {
        panel.prompt = prompt
      }
      if let rawInitial = initialDirectory?.trimmingCharacters(in: .whitespacesAndNewlines),
         !rawInitial.isEmpty {
        let expanded = window.expandHomePath(rawInitial)
        if expanded.hasPrefix("/") {
          panel.directoryURL = URL(fileURLWithPath: expanded, isDirectory: true)
        }
      }
      panel.beginSheetModal(for: window) { response in
        if response == .OK, let path = panel.url?.path, !path.isEmpty {
          result(path)
        } else {
          result(nil)
        }
      }
    }
  }

  private func expandHomePath(_ raw: String) -> String {
    let home = realHomeDirectory()
    if raw == "~" || raw == "~/" {
      return home
    }
    if raw.hasPrefix("~/") {
      let suffix = String(raw.dropFirst(2))
      return (home as NSString).appendingPathComponent(suffix)
    }
    return raw
  }

  private func realHomeDirectory() -> String {
    if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
      return String(cString: dir)
    }
    return NSHomeDirectory()
  }

  private static func authorizationStatusString(_ status: UNAuthorizationStatus) -> String {
    switch status {
    case .authorized:
      return "authorized"
    case .denied:
      return "denied"
    case .notDetermined:
      return "notDetermined"
    case .provisional:
      return "provisional"
    @unknown default:
      return "notDetermined"
    }
  }

  private func getNotificationPermissionStatus(result: @escaping FlutterResult) {
    guard Bundle.main.bundleIdentifier != nil else {
      result("unsupported")
      return
    }
    UNUserNotificationCenter.current().getNotificationSettings { settings in
      let status = Self.authorizationStatusString(settings.authorizationStatus)
      DispatchQueue.main.async {
        result(status)
      }
    }
  }

  private func requestNotificationPermission(result: @escaping FlutterResult) {
    guard Bundle.main.bundleIdentifier != nil else {
      result("unsupported")
      return
    }
    let center = UNUserNotificationCenter.current()
    center.requestAuthorization(options: [.alert, .badge, .sound]) { _, _ in
      center.getNotificationSettings { settings in
        let status = Self.authorizationStatusString(settings.authorizationStatus)
        DispatchQueue.main.async {
          result(status)
        }
      }
    }
  }

  private func showNativeNotification(args: [String: Any], result: @escaping FlutterResult) {
    guard Bundle.main.bundleIdentifier != nil else {
      result(false)
      return
    }
    let identifier = (args["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    let requestId = (identifier != nil && !identifier!.isEmpty) ? identifier! : UUID().uuidString
    let title = (args["title"] as? String) ?? "SuperAgent"
    let subtitle = (args["subtitle"] as? String) ?? ""
    let body = (args["body"] as? String) ?? ""

    let content = UNMutableNotificationContent()
    content.title = title
    if !subtitle.isEmpty {
      content.subtitle = subtitle
    }
    content.body = body
    content.sound = .default

    var userInfo: [String: Any] = [:]
    if let targetKey = args["targetKey"] as? String, !targetKey.isEmpty {
      userInfo["targetKey"] = targetKey
    }
    if let targetKind = args["targetKind"] as? String, !targetKind.isEmpty {
      userInfo["targetKind"] = targetKind
    }
    if let targetId = args["targetId"] as? String, !targetId.isEmpty {
      userInfo["targetId"] = targetId
    }
    if let conversationTargetId = args["conversationTargetId"] as? String,
       !conversationTargetId.isEmpty {
      userInfo["conversationTargetId"] = conversationTargetId
    }
    if let isTest = args["isTest"] as? Bool, isTest {
      userInfo["isTest"] = true
    }
    content.userInfo = userInfo

    let center = UNUserNotificationCenter.current()
    center.getNotificationSettings { settings in
      let status = settings.authorizationStatus
      guard status == .authorized || status == .provisional else {
        DispatchQueue.main.async {
          result(false)
        }
        return
      }
      let request = UNNotificationRequest(identifier: requestId, content: content, trigger: nil)
      center.add(request) { error in
        DispatchQueue.main.async {
          result(error == nil)
        }
      }
    }
  }

  private func removeDeliveredNativeNotifications(ids: [String], result: @escaping FlutterResult) {
    guard Bundle.main.bundleIdentifier != nil, !ids.isEmpty else {
      result(nil)
      return
    }
    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
    DispatchQueue.main.async {
      result(nil)
    }
  }

  private func openNotificationSystemSettings(result: @escaping FlutterResult) {
    DispatchQueue.main.async {
      var opened = false
      if #available(macOS 13.0, *),
         let modernUrl = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
        opened = NSWorkspace.shared.open(modernUrl)
      }
      if !opened,
         let legacyUrl = URL(string: "x-apple.systempreferences:com.apple.preference.notifications") {
        opened = NSWorkspace.shared.open(legacyUrl)
      }
      result(opened)
    }
  }
}


/// Monospace font families installed on this machine.
///
/// AppKit's fixed-pitch trait bit misses many coding fonts (Nerd Fonts and
/// several programming typefaces do not set it), so well-known coding family
/// names are merged in from the full family list as well.
private func listMonospaceFontFamilies() -> [String] {
  var families = Set<String>()
  let manager = NSFontManager.shared
  let codingHints = [
    "mono", "code", "nerd", "consola", "menlo", "courier",
    "fira", "hack", "inconsolata", "iosevka", "sarasa",
  ]

  // `availableFontNames(with:)` is unreliable across macOS releases (its
  // Any? result can fail the array cast, silently dropping genuine fixed
  // pitch families such as PT Mono). Walk families and ask AppKit whether a
  // concrete member font is fixed pitch instead. This runs once when Settings
  // opens; a few hundred families are cheap enough for that one-shot scan.
  for family in manager.availableFontFamilies {
    if family.hasPrefix(".") { continue }
    // NSFont accepts the family name for its regular member; `isFixedPitch`
    // is the same AppKit property fixed-pitch font matching ultimately uses.
    let isMonospace = NSFont(name: family, size: 12)?.isFixedPitch == true
    let lowered = family.lowercased()
    if isMonospace || codingHints.contains(where: { lowered.contains($0) }) {
      families.insert(family)
    }
  }
  return families.sorted()
}

private func isLoopbackPreviewURL(_ url: URL?) -> Bool {
  guard let url = url,
        let scheme = url.scheme?.lowercased(),
        scheme == "http" || scheme == "https",
        let host = url.host?.lowercased()
  else {
    return false
  }
  return host == "localhost" || host == "127.0.0.1" || host == "::1"
}

private final class PreviewWebViewFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> (FlutterMessageCodec & NSObjectProtocol) {
    return FlutterStandardMessageCodec.sharedInstance()
  }

  func create(
    withViewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> NSView {
    let params = args as? [String: Any]
    let initialUrl = params?["url"] as? String
    return PreviewWebViewContainer(
      viewId: viewId,
      initialUrl: initialUrl,
      messenger: messenger
    )
  }
}

private final class PreviewWebViewContainer: NSView, WKNavigationDelegate {
  private let webView: WKWebView
  private let channel: FlutterMethodChannel

  init(viewId: Int64, initialUrl: String?, messenger: FlutterBinaryMessenger) {
    let config = WKWebViewConfiguration()
    self.webView = WKWebView(frame: .zero, configuration: config)
    self.channel = FlutterMethodChannel(
      name: "superagent/preview_webview_\(viewId)",
      binaryMessenger: messenger
    )
    super.init(frame: .zero)

    self.webView.navigationDelegate = self
    self.webView.translatesAutoresizingMaskIntoConstraints = false
    self.addSubview(self.webView)
    NSLayoutConstraint.activate([
      self.webView.leadingAnchor.constraint(equalTo: self.leadingAnchor),
      self.webView.trailingAnchor.constraint(equalTo: self.trailingAnchor),
      self.webView.topAnchor.constraint(equalTo: self.topAnchor),
      self.webView.bottomAnchor.constraint(equalTo: self.bottomAnchor),
    ])

    self.channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      let args = call.arguments as? [String: Any]
      switch call.method {
      case "loadUrl":
        if let raw = args?["url"] as? String,
           let url = URL(string: raw),
           isLoopbackPreviewURL(url) {
          self.webView.load(URLRequest(url: url))
          result(true)
        } else {
          result(false)
        }
      case "reload":
        self.webView.reload()
        result(true)
      case "goBack":
        if self.webView.canGoBack {
          self.webView.goBack()
        }
        result(self.webView.canGoBack)
      case "goForward":
        if self.webView.canGoForward {
          self.webView.goForward()
        }
        result(self.webView.canGoForward)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    if let raw = initialUrl,
       let url = URL(string: raw),
       isLoopbackPreviewURL(url) {
      self.webView.load(URLRequest(url: url))
    }
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    if let url = navigationAction.request.url, isLoopbackPreviewURL(url) {
      decisionHandler(.allow)
    } else {
      decisionHandler(.cancel)
    }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    channel.invokeMethod("onNavigationChanged", arguments: [
      "url": webView.url?.absoluteString ?? "",
      "canGoBack": webView.canGoBack,
      "canGoForward": webView.canGoForward,
    ])
  }
}

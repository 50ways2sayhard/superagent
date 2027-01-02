import Cocoa
import Darwin
import FlutterMacOS
import UserNotifications

@main
class AppDelegate: FlutterAppDelegate, UNUserNotificationCenterDelegate {
  var stopManagedHubOnQuit: Bool = false
  var managedHubPid: Int32 = 0
  var managedHubPidFile: String? = nil
  var notificationsChannel: FlutterMethodChannel? = nil
  var deepLinksChannel: FlutterMethodChannel? = nil
  private var pendingNotificationClick: [String: Any]? = nil
  private var dartReadyForNotificationClicks: Bool = false
  static let maxPendingDeepLinks = 32
  private var pendingDeepLinks: [String] = []
  private var dartReadyForDeepLinks: Bool = false

  override func applicationWillFinishLaunching(_ notification: Notification) {
    super.applicationWillFinishLaunching(notification)
    if Bundle.main.bundleIdentifier != nil {
      UNUserNotificationCenter.current().delegate = self
    }
  }

  func consumePendingNotificationClick() -> [String: Any]? {
    dartReadyForNotificationClicks = true
    let payload = pendingNotificationClick
    pendingNotificationClick = nil
    return payload
  }

  func consumePendingDeepLinks() -> [String] {
    dartReadyForDeepLinks = true
    let links = pendingDeepLinks
    pendingDeepLinks.removeAll()
    return links
  }

  @discardableResult
  func handleIncomingDeepLinkUrls(_ urls: [URL], activateApp: Bool = true) -> [String] {
    let accepted = urls.compactMap { url -> String? in
      guard let scheme = url.scheme?.lowercased(), scheme == "superagent" else {
        return nil
      }
      let raw = url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
      return raw.isEmpty ? nil : raw
    }
    guard !accepted.isEmpty else { return [] }

    let deliver = { [weak self] in
      guard let self = self else { return }
      if activateApp {
        NSApp.activate(ignoringOtherApps: true)
        if let window = self.mainFlutterWindow {
          if window.isMiniaturized {
            window.deminiaturize(nil)
          }
          window.makeKeyAndOrderFront(nil)
        }
      }
      if self.dartReadyForDeepLinks, let channel = self.deepLinksChannel {
        for link in accepted {
          channel.invokeMethod("onDeepLink", arguments: link)
        }
      } else {
        self.pendingDeepLinks.append(contentsOf: accepted)
        if self.pendingDeepLinks.count > Self.maxPendingDeepLinks {
          self.pendingDeepLinks.removeFirst(
            self.pendingDeepLinks.count - Self.maxPendingDeepLinks
          )
        }
      }
    }

    if Thread.isMainThread {
      deliver()
    } else {
      DispatchQueue.main.async(execute: deliver)
    }
    return accepted
  }

  override func application(_ application: NSApplication, open urls: [URL]) {
    let handled = handleIncomingDeepLinkUrls(urls)
    if handled.count < urls.count {
      let unhandled = urls.filter { $0.scheme?.lowercased() != "superagent" }
      if !unhandled.isEmpty {
        super.application(application, open: unhandled)
      }
    }
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    let isTest = (notification.request.content.userInfo["isTest"] as? Bool) ?? false
    DispatchQueue.main.async { [weak self] in
      let window = self?.mainFlutterWindow
      let isWindowFocused =
        NSApp.isActive
        && (window?.isKeyWindow == true)
        && !(window?.isMiniaturized ?? false)
        && (window?.isVisible ?? false)
      if isTest || !isWindowFocused {
        if #available(macOS 11.0, *) {
          completionHandler([.banner, .sound])
        } else {
          completionHandler([.alert, .sound])
        }
        return
      }
      // Suppress OS banners while the main window is visibly focused; Dart also
      // suppresses banners when focused, so this acts as defense-in-depth.
      completionHandler([])
    }
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else {
      DispatchQueue.main.async {
        completionHandler()
      }
      return
    }
    let userInfo = response.notification.request.content.userInfo
    var payload: [String: Any] = [:]
    if let targetKey = userInfo["targetKey"] as? String, !targetKey.isEmpty {
      payload["targetKey"] = targetKey
    }
    if let targetKind = userInfo["targetKind"] as? String, !targetKind.isEmpty {
      payload["targetKind"] = targetKind
    }
    if let targetId = userInfo["targetId"] as? String, !targetId.isEmpty {
      payload["targetId"] = targetId
    }
    if let conversationTargetId = userInfo["conversationTargetId"] as? String,
       !conversationTargetId.isEmpty {
      payload["conversationTargetId"] = conversationTargetId
    }

    DispatchQueue.main.async { [weak self] in
      NSApp.activate(ignoringOtherApps: true)
      if let window = self?.mainFlutterWindow {
        if window.isMiniaturized {
          window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
      }
      if !payload.isEmpty, let self = self {
        if self.dartReadyForNotificationClicks, let channel = self.notificationsChannel {
          channel.invokeMethod("onNotificationClicked", arguments: payload)
        } else {
          self.pendingNotificationClick = payload
        }
      }
      completionHandler()
    }
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  override func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if stopManagedHubOnQuit && managedHubPid > 0 {
      stopManagedHubProcessIfMatching()
    }
    return .terminateNow
  }

  private func stopManagedHubProcessIfMatching() {
    let pid = managedHubPid
    if let pidFile = managedHubPidFile, !pidFile.isEmpty {
      guard let raw = try? String(contentsOfFile: pidFile, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines),
        let filePid = Int32(raw),
        filePid == pid
      else {
        return
      }
    }
    if kill(pid, 0) != 0 {
      return
    }
    _ = kill(pid, SIGTERM)
    let deadline = Date().addingTimeInterval(2.0)
    while Date() < deadline {
      if kill(pid, 0) != 0 {
        break
      }
      usleep(50_000)
    }
    if kill(pid, 0) != 0, let pidFile = managedHubPidFile, !pidFile.isEmpty {
      try? FileManager.default.removeItem(atPath: pidFile)
    }
  }
}

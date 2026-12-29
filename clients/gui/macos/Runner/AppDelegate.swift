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
  private var pendingNotificationClick: [String: Any]? = nil

  override func applicationDidFinishLaunching(_ notification: Notification) {
    super.applicationDidFinishLaunching(notification)
    if Bundle.main.bundleIdentifier != nil {
      UNUserNotificationCenter.current().delegate = self
    }
  }

  func consumePendingNotificationClick() -> [String: Any]? {
    let payload = pendingNotificationClick
    pendingNotificationClick = nil
    return payload
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    let isTest = (notification.request.content.userInfo["isTest"] as? Bool) ?? false
    if isTest {
      if #available(macOS 11.0, *) {
        completionHandler([.banner, .sound])
      } else {
        completionHandler([.alert, .sound])
      }
      return
    }
    // Suppress OS banners while the app is active/focused; Dart also suppresses
    // banners when focused, so this acts as defense-in-depth.
    completionHandler([])
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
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
      if !payload.isEmpty {
        if let channel = self?.notificationsChannel {
          channel.invokeMethod("onNotificationClicked", arguments: payload)
        } else {
          self?.pendingNotificationClick = payload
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

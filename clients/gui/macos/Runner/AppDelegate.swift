import Cocoa
import Darwin
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  var stopManagedHubOnQuit: Bool = false
  var managedHubPid: Int32 = 0
  var managedHubPidFile: String? = nil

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

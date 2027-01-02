import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var deepLinksChannel: FlutterMethodChannel? = nil
  static let maxPendingDeepLinks = 32
  private var pendingDeepLinks: [String] = []
  private var dartReadyForDeepLinks: Bool = false

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    if let url = launchOptions?[.url] as? URL {
      handleIncomingDeepLinkUrl(url)
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    if handleIncomingDeepLinkUrl(url) {
      return true
    }
    return super.application(app, open: url, options: options)
  }

  @discardableResult
  func handleIncomingDeepLinkUrl(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased(), scheme == "superagent" else {
      return false
    }
    let raw = url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !raw.isEmpty else { return false }
    if dartReadyForDeepLinks, let channel = deepLinksChannel {
      channel.invokeMethod("onDeepLink", arguments: raw)
    } else {
      if pendingDeepLinks.count >= Self.maxPendingDeepLinks {
        pendingDeepLinks.removeFirst(
          pendingDeepLinks.count - Self.maxPendingDeepLinks + 1
        )
      }
      pendingDeepLinks.append(raw)
    }
    return true
  }

  func consumePendingDeepLinks() -> [String] {
    dartReadyForDeepLinks = true
    let links = pendingDeepLinks
    pendingDeepLinks.removeAll()
    return links
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let channel = FlutterMethodChannel(
      name: "superagent/deep_links",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "consumePendingDeepLinks":
        result(self?.consumePendingDeepLinks() ?? [String]())
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    deepLinksChannel = channel
  }
}

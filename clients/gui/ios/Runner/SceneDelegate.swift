import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    if let appDelegate = UIApplication.shared.delegate as? AppDelegate {
      for context in connectionOptions.urlContexts {
        appDelegate.handleIncomingDeepLinkUrl(context.url)
      }
    }
    super.scene(scene, willConnectTo: session, options: connectionOptions)
  }

  override func scene(
    _ scene: UIScene,
    openURLContexts URLContexts: Set<UIOpenURLContext>
  ) {
    var unhandled = Set<UIOpenURLContext>()
    if let appDelegate = UIApplication.shared.delegate as? AppDelegate {
      for context in URLContexts {
        if !appDelegate.handleIncomingDeepLinkUrl(context.url) {
          unhandled.insert(context)
        }
      }
    } else {
      unhandled = URLContexts
    }
    if !unhandled.isEmpty {
      super.scene(scene, openURLContexts: unhandled)
    }
  }
}

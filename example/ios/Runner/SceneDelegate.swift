import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  /// A cold start by a seed link. With scenes, the launch URL reaches only the scene's connection options,
  /// and the `app_links` plugin listens on the application delegate, so the app would start with no link.
  /// This sends the launch URL down the path a link to the running app takes.
  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    guard let url = connectionOptions.urlContexts.first?.url else { return }
    _ = UIApplication.shared.delegate?.application?(UIApplication.shared, open: url, options: [:])
  }
}

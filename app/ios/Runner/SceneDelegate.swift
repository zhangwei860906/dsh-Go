import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    // Capture the PAW URL before the Flutter engine or its plugin is ready.
    connectionOptions.urlContexts.forEach { _ = DshPlugin.receivePawAgentLink($0.url) }
    super.scene(scene, willConnectTo: session, options: connectionOptions)
  }

  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    let other = URLContexts.filter { !DshPlugin.receivePawAgentLink($0.url) }
    if !other.isEmpty { super.scene(scene, openURLContexts: Set(other)) }
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    StartupWatch.shared.arm((scene as? UIWindowScene)?.windows.first)
    if #available(iOS 16.2, *) {
      Task { @MainActor in _ = PAWAgentLiveActivity.ensure() }
    }
  }
}

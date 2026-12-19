import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // flutter_local_notifications (local care reminders): the AppDelegate is
    // the notification-center delegate, so a reminder shows in the foreground
    // and its tap reaches Dart. firebase_messaging 17.x sees that this
    // delegate conforms to FlutterAppLifeCycleProvider and does not replace
    // it; FlutterAppDelegate forwards each callback to both plugins, and
    // flutter_local_notifications ignores notifications that are not its own.
    UNUserNotificationCenter.current().delegate = self as? UNUserNotificationCenterDelegate
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
  }
}

"""Execute the actual native message replacement handler with a fake center."""

import pathlib
import subprocess
import sys
import tempfile
import unittest

SOURCE = pathlib.Path(__file__).resolve().parents[1] / "Runner/AppDelegate.swift"


def handler_source():
    source = SOURCE.read_text(encoding="utf-8")
    start = "  private func handlePrepareLocalMessageNotification("
    end = "  // MARK: - Story remote route replacement"
    assert source.count(start) == 1 and source.count(end) == 1
    handler = start + source.split(start, 1)[1].split(end, 1)[0]
    helpers_start = "  private func validNotificationRouteString("
    helpers_end = "  // MARK: - End story remote route replacement"
    route_helpers = helpers_start + source.split(helpers_start, 1)[1].split(helpers_end, 1)[0]
    dictionary_start = "  private func notificationDictionary("
    dictionary_end = "  private func currentApnsEnvironment()"
    dictionary_helpers = dictionary_start + source.split(dictionary_start, 1)[1].split(dictionary_end, 1)[0]
    assert 'case "prepareLocalMessageNotification":' in source
    return handler + route_helpers + dictionary_helpers


FAKES = r"""
import Foundation
typealias FlutterResult = (Any?) -> Void
struct FlutterMethodCall { let arguments: Any? }
class UNPushNotificationTrigger {}
struct Content { let userInfo: [AnyHashable: Any]; let categoryIdentifier: String }
struct Request { let identifier: String; let trigger: Any?; let content: Content }
struct Notification { let request: Request }
class UNUserNotificationCenter {
  static let center = UNUserNotificationCenter()
  var delivered: [Notification] = []
  var removed: [String] = []
  var queries = 0
  var holdNext = false
  var pending: (([Notification]) -> Void)?
  static func current() -> UNUserNotificationCenter { center }
  func getDeliveredNotifications(_ body: @escaping ([Notification]) -> Void) {
    queries += 1
    if holdNext { holdNext = false; pending = body; return }
    body(delivered)
  }
  func release() { let body = pending; pending = nil; body?(delivered) }
  func removeDeliveredNotifications(withIdentifiers ids: [String]) { removed += ids }
}
"""


HARNESS = r"""
@main struct Controls {
  static func main() {
    let app = AppDelegate()
    let center = UNUserNotificationCenter.center
    let route: [String: Any] = ["client_id": "account-a", "room_id": "!room:a", "event_id": "$event"]
    func alert(_ id: String, _ payload: [String: Any], rendered: Bool = false,
               richActions: Bool = true, remote: Bool = true) -> Notification {
      var userInfo = payload
      if rendered { userInfo["chat.intergalactic.nse_rendered.v1"] = true }
      return Notification(request: Request(identifier: id,
        trigger: remote ? UNPushNotificationTrigger() : nil,
        content: Content(userInfo: userInfo,
          categoryIdentifier: rendered && richActions ? "chat.intergalactic.rich_message.v1" : "")))
    }
    func invoke(_ arguments: Any?) -> Bool {
      var value: Bool?
      var calls = 0
      app.invoke(arguments) { answer in calls += 1; value = answer as? Bool }
      let deadline = Date().addingTimeInterval(2)
      while value == nil && Date() < deadline {
        _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
      }
      precondition(calls == 1 && value != nil)
      return value!
    }
    func remove(_ arguments: Any?) -> Int {
      var value: Int?
      app.remove(arguments) { answer in value = answer as? Int }
      let deadline = Date().addingTimeInterval(2)
      while value == nil && Date() < deadline {
        _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
      }
      precondition(value != nil)
      return value!
    }
    // The earlier dedupe lookup missed the push. At the later boundary a
    // rendered alert must survive, even when a generic duplicate also exists.
    center.delivered = [
      alert("rendered", route, rendered: true, richActions: false), alert("generic", route),
      alert("other-account", ["client_id":"account-b", "room_id":"!room:a", "event_id":"$event"], rendered:true),
      alert("other-room", ["client_id":"account-a", "room_id":"!room:b", "event_id":"$event"], rendered:true),
      alert("local", route, remote:false)
    ]
    precondition(invoke(route))
    precondition(center.removed.isEmpty)
    precondition(invoke(route.merging(["query_only": true]) { _, new in new }))
    precondition(center.removed.isEmpty)
    precondition(remove(route) == 1 && center.removed == ["generic"])
    center.removed = []
    center.delivered = [alert("generic", route)]
    precondition(!invoke(route))
    precondition(center.removed.isEmpty)
    precondition(remove(route) == 1 && center.removed == ["generic"])
    center.removed = []
    center.holdNext = true
    var lateAnswer: Bool?
    app.invoke(route) { lateAnswer = $0 as? Bool }
    precondition(lateAnswer == nil && center.removed.isEmpty)
    center.release()
    let lateDeadline = Date().addingTimeInterval(2)
    while lateAnswer == nil && Date() < lateDeadline {
      _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    precondition(lateAnswer == false && center.removed.isEmpty)
    center.delivered = [alert("other", ["data": ["clientID":"account-a", "roomId":"!room:a", "eventId":"$other"]], rendered:true)]
    precondition(!invoke(route) && center.removed.isEmpty)
    center.delivered = [alert("nested", ["data": ["clientID":"account-a", "roomId":"!room:a", "eventId":"$event"]], rendered:true)]
    precondition(invoke(route))
    center.delivered = [alert("conflict", route.merging(["eventID":"$other"]) { _, new in new }, rendered:true)]
    precondition(!invoke(route))
    let before = center.queries
    for key in ["client_id", "room_id", "event_id"] {
      var bad = route; bad.removeValue(forKey:key)
      precondition(!invoke(bad))
    }
    precondition(center.queries == before)
  }
}
"""


@unittest.skipUnless(sys.platform == "darwin", "Swift fixture requires macOS")
class MessageRemoteReplacementTests(unittest.TestCase):
    def test_no_event_only_modifier_remains_in_dispatch(self):
        manager = (SOURCE.parents[2] / "lib/client/components/push_notification/notification_manager.dart").read_text()
        notifier = (SOURCE.parents[2] / "lib/client/components/push_notification/ios/ios_notifier.dart").read_text()
        self.assertNotIn("NotificationModifierSuppressExtensionDelivered", manager)
        self.assertNotIn("deliveredRemoteEventIds", notifier)
        self.assertIn("selectedNotifier.notify(content!)", manager)

    def test_late_rendered_alert_is_preserved(self):
        source = (FAKES + "\nclass AppDelegate {\n"
                  '  private let extensionRenderedMarker = "chat.intergalactic.nse_rendered.v1"\n'
                  "  private func developerModeEnabledForE10Measurement() -> Bool { false }\n"
                  + handler_source()
                  + "  func invoke(_ arguments: Any?, result: @escaping FlutterResult) {\n"
                  + "    handlePrepareLocalMessageNotification(call: FlutterMethodCall(arguments: arguments), result: result)\n"
                  + "  }\n  func remove(_ arguments: Any?, result: @escaping FlutterResult) {\n"
                  + "    handleRemoveGenericRemoteMessageNotification(call: FlutterMethodCall(arguments: arguments), result: result)\n"
                  + "  }\n}\n" + HARNESS)
        with tempfile.TemporaryDirectory(prefix="message-replacement-") as temp:
            swift = pathlib.Path(temp) / "Control.swift"
            binary = pathlib.Path(temp) / "control"
            swift.write_text(source)
            build = subprocess.run(["swiftc", "-parse-as-library", str(swift), "-o", str(binary)],
                                   capture_output=True, text=True, timeout=60)
            self.assertEqual(build.returncode, 0, build.stderr)
            run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=15)
            self.assertEqual(run.returncode, 0, run.stderr)

    def test_iphoneos_notification_api_typecheck(self):
        sdk = subprocess.check_output(
            ["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True
        ).strip()
        source = (
            "import Foundation\nimport UserNotifications\n"
            "typealias FlutterResult = (Any?) -> Void\n"
            "struct FlutterMethodCall { let arguments: Any? }\n"
            "class AppDelegate {\n"
            '  private let extensionRenderedMarker = "chat.intergalactic.nse_rendered.v1"\n'
            "  private func developerModeEnabledForE10Measurement() -> Bool { false }\n"
            + handler_source()
            + "}\n"
            + 'func markRendered(_ replacement: UNMutableNotificationContent) {\n'
            + '  replacement.userInfo["chat.intergalactic.nse_rendered.v1"] = true\n}\n'
        )
        nse = (SOURCE.parents[1] / "InterGalactic Notification Extension/NotificationService.swift").read_text()
        self.assertIn('replacement.userInfo["chat.intergalactic.nse_rendered.v1"] = true', nse)
        with tempfile.TemporaryDirectory(prefix="message-replacement-sdk-") as temp:
            swift = pathlib.Path(temp) / "Control.swift"
            swift.write_text(source)
            result = subprocess.run(
                ["xcrun", "--sdk", "iphoneos", "swiftc", "-typecheck",
                 "-target", "arm64-apple-ios14.0", "-sdk", sdk, str(swift)],
                capture_output=True, text=True, timeout=60,
            )
            self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()

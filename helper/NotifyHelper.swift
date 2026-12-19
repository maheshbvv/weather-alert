import AppKit
import Foundation
import UserNotifications

// Posts one macOS notification with the Climate Alert app name and icon.
// Usage: ClimateNotify <outfile> <title> <body> [default|none]
// Writes "OK" or "ERR <reason>" to <outfile>.
// A custom sound file is played by the alert program with afplay instead.

let arguments = CommandLine.arguments
let outPath = arguments.count > 1 ? arguments[1] : ""

func finish(_ text: String, code: Int32) -> Never {
    if !outPath.isEmpty {
        try? text.write(toFile: outPath, atomically: true, encoding: .utf8)
    }
    exit(code)
}

guard arguments.count >= 4 else {
    finish("ERR missing arguments", code: 2)
}

let title = arguments[2]
let body = arguments[3]
let soundMode = arguments.count > 4 ? arguments[4] : "default"

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}

let center = UNUserNotificationCenter.current()
let delegate = NotificationDelegate()
center.delegate = delegate

DispatchQueue.main.asyncAfter(deadline: .now() + 75) {
    finish("ERR timed out. Check the notification permission prompt.", code: 6)
}

center.requestAuthorization(options: [.alert, .sound]) { granted, error in
    if let error {
        if (error as NSError).code == 1 {
            finish("ERR notifications are off for Climate Alert. Turn it on in System Settings > Notifications > Climate Alert.", code: 4)
        }
        finish("ERR permission error: \(error.localizedDescription)", code: 3)
    }
    if !granted {
        finish("ERR notifications are off for Climate Alert. Turn it on in System Settings > Notifications > Climate Alert.", code: 4)
    }

    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.sound = soundMode == "none" ? nil : .default

    let request = UNNotificationRequest(
        identifier: UUID().uuidString,
        content: content,
        trigger: nil
    )

    center.add(request) { error in
        if let error {
            finish("ERR could not send: \(error.localizedDescription)", code: 5)
        }
        // Give Notification Center a moment to show the banner.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            finish("OK", code: 0)
        }
    }
}

RunLoop.main.run()

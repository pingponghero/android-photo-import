import Foundation

/// Step-by-step instructions for turning on USB debugging on a Samsung phone (One UI).
/// `imageName` is the name of a screenshot to show with the step; until real screenshots
/// are added, the guide shows a placeholder.
struct GuideStep: Identifiable {
    let id: Int
    let title: String
    let detail: String
    var imageName: String? = nil
}

enum Guide {
    static let samsungUSBDebugging: [GuideStep] = [
        GuideStep(id: 1, title: "Open Settings, then About phone",
                  detail: "Scroll to the bottom of Settings and tap \"About phone\", then \"Software information\"."),
        GuideStep(id: 2, title: "Tap \"Build number\" 7 times",
                  detail: "Tap it quickly, 7 times in a row. Enter your phone's PIN if it asks. You will see \"Developer mode has been turned on\"."),
        GuideStep(id: 3, title: "Open Developer options",
                  detail: "Go back to Settings. A new item, \"Developer options\", is now at the very bottom. Tap it."),
        GuideStep(id: 4, title: "Turn on USB debugging",
                  detail: "Switch on \"USB debugging\" and tap OK. This only lets a computer you approve talk to your phone."),
        GuideStep(id: 5, title: "Plug in and choose File transfer",
                  detail: "Connect the USB cable. Swipe down from the top of the phone, tap the \"USB\" notification, and choose \"File transfer\"."),
        GuideStep(id: 6, title: "Tap Allow on the phone",
                  detail: "A message asks \"Allow USB debugging?\". Tick \"Always allow from this computer\" and tap Allow. This app notices right away."),
    ]
}

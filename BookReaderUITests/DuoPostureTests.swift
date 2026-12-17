import Darwin
import XCTest

/// Sets the iPhone Duo simulator's hinge and orientation from inside the test, with the same vendor-defined
/// HID event Device Hub's hinge slider sends (see .github/scripts/duo_posture.m). Private interfaces, looked
/// up at run time: if they're missing, `isAvailable` is false and the posture steps are skipped.
private enum Posture {
    private typealias CreateClient = @convention(c) (CFAllocator?, Int32, CFDictionary?) -> OpaquePointer?
    private typealias CreateVendorEvent = @convention(c) (CFAllocator?, UInt64, UInt32, UInt32, UInt32,
                                                          UnsafePointer<UInt8>?, CFIndex, UInt32) -> OpaquePointer?
    private typealias Dispatch = @convention(c) (OpaquePointer?, OpaquePointer?) -> Void
    private typealias Serialize = @convention(c) (CFTypeRef?, CFOptionFlags) -> Unmanaged<CFData>?

    private static let iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW)

    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        guard let handle = iokit ?? dlopen(nil, RTLD_NOW), let pointer = dlsym(handle, name) else { return nil }
        return unsafeBitCast(pointer, to: type)
    }

    private static let createClient = symbol("IOHIDEventSystemClientCreateWithType", as: CreateClient.self)
    private static let createEvent = symbol("IOHIDEventCreateVendorDefinedEvent", as: CreateVendorEvent.self)
    private static let dispatchEvent = symbol("IOHIDEventSystemClientDispatchEvent", as: Dispatch.self)
    private static let serialize = symbol("IOCFSerialize", as: Serialize.self)
    private static let client: OpaquePointer? = createClient?(nil, 4, nil)

    static var isAvailable: Bool { client != nil && createEvent != nil && dispatchEvent != nil && serialize != nil }

    private static func send(source: String, type: String, value: Any) {
        guard let client, let createEvent, let dispatchEvent, let serialize else { return }
        for provider in ["com.apple.Virtualization.VirtualMachines", "com.apple.Virtualization"] {
            let payload: NSDictionary = ["provider": provider, "source": source, "type": type, "value": value]
            guard let data = serialize(payload, 1)?.takeRetainedValue() else { continue }
            let event = createEvent(nil, mach_absolute_time(), 0xFF61, 0x5B, 0,
                                    CFDataGetBytePtr(data), CFDataGetLength(data), 0)
            if let event { dispatchEvent(client, event) }
        }
    }

    /// 0 is closed (outer screen), 180 is open flat (inner screen). Moves there gradually, like a hand would.
    static func hinge(from: Double, to: Double, seconds: Double = 1) {
        let steps = max(1, Int(seconds * 60))
        for i in 1...steps {
            let t = Double(i) / Double(steps)
            let eased = t * t * (3 - 2 * t)
            send(source: "hinge-slider-control", type: "range", value: from + (to - from) * eased)
            usleep(16_666)
        }
    }

    /// portrait, landscape-left or landscape-right.
    static func orient(_ name: String) {
        send(source: "orientation-picker-control", type: "enum", value: name)
    }
}

/// Screenshots of the Duo's inner screen and postures. Runs only on the iPhone Duo simulator in CI.
final class DuoPostureTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
    }

    /// XCUIScreen.main stays the outer display, which is off while the Duo is open, so capture every
    /// screen; the dark one is simply the display that's off.
    private func snap(_ app: XCUIApplication, _ name: String) {
        for (index, screen) in XCUIScreen.screens.enumerated() {
            let attachment = XCTAttachment(screenshot: screen.screenshot())
            attachment.name = index == 0 ? name : "\(name)-screen\(index)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    @discardableResult
    private func tap(_ element: XCUIElement, timeout: TimeInterval = 4) -> Bool {
        guard element.waitForExistence(timeout: timeout) else { return false }
        element.tap()
        return true
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func back(_ app: XCUIApplication) {
        let column = app.buttons.matching(NSPredicate(format: "identifier == 'BackButton' OR label == 'Back'")).firstMatch
        if column.exists && column.isHittable {
            column.tap()
            return
        }
        let bar = app.navigationBars.buttons.element(boundBy: 0)
        if bar.exists { bar.tap() }
    }

    private func tab(_ app: XCUIApplication, _ name: String) -> Bool {
        let predicate = NSPredicate(format: "label BEGINSWITH %@", name)
        let inBar = app.tabBars.buttons.matching(predicate).firstMatch
        if inBar.waitForExistence(timeout: 1) { return tap(inBar) }
        return tap(app.buttons.matching(predicate).firstMatch, timeout: 2)
    }

    @MainActor
    func testInnerScreen() throws {
        try XCTSkipUnless(Posture.isAvailable, "No HID event client: can't change the hinge here")
        Posture.orient("portrait")
        Posture.hinge(from: 0, to: 180)
        sleep(3)

        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()
        sleep(3)
        snap(app, "20-open-library")

        if tap(element(app, "series.Tidebreaker")) {
            sleep(2)
            snap(app, "21-open-series")
            back(app)
            sleep(1)
        }
        if tab(app, "Reading Now") {
            sleep(2)
            snap(app, "22-open-reading-now")
        }
        if tab(app, "Needs Review") {
            sleep(2)
            snap(app, "23-open-needs-review")
        }
        if tab(app, "Settings") {
            sleep(2)
            snap(app, "24-open-settings")
        }
        if tab(app, "Search") {
            sleep(2)
            snap(app, "25-open-search")
        }
        if tab(app, "Library"), tap(element(app, "continue.Tidebreaker")) || tap(app.buttons["Resume"], timeout: 1) {
            sleep(3)
            snap(app, "26-open-reader-spread")
            // The middle of the window (not the app's frame, which can describe the outer screen) shows
            // the controls; the spine sits there, inside the middle tap zone.
            let window = app.windows.firstMatch
            let frames = XCTAttachment(string: "app \(app.frame) window \(window.frame)")
            frames.name = "26-frames"
            frames.lifetime = .keepAlways
            add(frames)
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.5)).tap()
            sleep(2)
            snap(app, "27-open-reader-controls")
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.5)).tap()
            sleep(1)

            // Tabletop: half open, held so the fold runs across. Page above, controls below.
            Posture.orient("landscape-left")
            Posture.hinge(from: 180, to: 95)
            sleep(3)
            snap(app, "28-tabletop-reader")

            // Inner screen held upright: one page at a time.
            Posture.hinge(from: 95, to: 180)
            sleep(3)
            snap(app, "29-inner-portrait-reader")

            // Folded shut: the outer screen takes over.
            Posture.orient("portrait")
            Posture.hinge(from: 180, to: 0)
            sleep(3)
            snap(app, "30-closed-reader")
        }
        Posture.orient("portrait")
        Posture.hinge(from: 0, to: 0, seconds: 0.1)
    }
}

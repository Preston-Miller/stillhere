// My location on the phone is the GPS, live while the app is on screen (no "Set location" as on the desktop).
// Each fix goes to location.json, the file the desktop app saves by hand, so the chat's map context reads it the same
// way, and to the page for the blue dot. GPS works with no signal; the first fix just takes longer.
//
// location.json: {"lng", "lat", "accuracy" (meters), "at" (Unix seconds of the fix), "gps": "on" | "waiting" | "denied"}.
// The last fix is kept while waiting for a new one, so the chat can say how old it is; it's removed if permission is.
//
// The compass goes only to the page (stillhereHeading): which way the phone points, for the cone on the blue dot,
// heading-up map and arrows to places, and the magnetic declination here, for bearings in Measure.

import CoreLocation
import UIKit
import WebKit

final class Location: NSObject, CLLocationManagerDelegate {
    static let shared = Location()

    private let manager = CLLocationManager()
    private let file = Shared.support.appendingPathComponent("location.json")
    private var last: CLLocation?      // last fix written to the file
    private var running = false
    weak var web: WKWebView?
    #if targetEnvironment(simulator)
    private var fakeHeading: Timer?   // the Simulator has no compass: STILLHERE_FAKE_HEADING=1 turns slowly instead
    #endif

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.activityType = .other
        manager.headingFilter = 2   // degrees
        // Headings are relative to the top of the screen, so they follow the phone when it turns sideways.
        // iOS only reports turns once asked to.
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        NotificationCenter.default.addObserver(forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.orient()
        }
    }

    private func orient() {
        switch UIDevice.current.orientation {
        case .landscapeLeft: manager.headingOrientation = .landscapeLeft
        case .landscapeRight: manager.headingOrientation = .landscapeRight
        case .portraitUpsideDown: manager.headingOrientation = .portraitUpsideDown
        case .portrait: manager.headingOrientation = .portrait
        default: break   // face up or down: keep the last one
        }
    }

    /// The app came on screen.
    func start() {
        running = true
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()   // the delegate starts updates once answered
        case .authorizedWhenInUse, .authorizedAlways: begin()
        default: denied()
        }
    }

    /// The app left the screen: no location in the background.
    func stop() {
        running = false
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
        #if targetEnvironment(simulator)
        fakeHeading?.invalidate(); fakeHeading = nil
        #endif
    }

    private func begin() {
        guard running else { return }
        // Until a new fix arrives, the saved one is old: say so, and keep it.
        if (last.map { -$0.timestamp.timeIntervalSinceNow > 15 }) ?? true { write(state: "waiting") }
        manager.startUpdatingLocation()
        orient()
        if CLLocationManager.headingAvailable() { manager.startUpdatingHeading() }
        #if targetEnvironment(simulator)
        // STILLHERE_FAKE_HEADING=1 turns slowly; any other number holds that heading (e.g. 90 = facing east).
        if let fake = ProcessInfo.processInfo.environment["STILLHERE_FAKE_HEADING"], fakeHeading == nil {
            let fixed = fake == "1" ? nil : Double(fake)
            var h = fixed ?? 0
            fakeHeading = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                if fixed == nil { h = (h + 3).truncatingRemainder(dividingBy: 360) }
                self?.sendHeading(h, declination: -10.6, accuracy: 10)
            }
        }
        #endif
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading heading: CLHeading) {
        guard heading.headingAccuracy >= 0 else { return }   // needs calibrating; iOS shows its own prompt for that
        // True north needs a location fix; until then it's -1 and the magnetic heading is the best there is.
        let truth = heading.trueHeading >= 0
        var decl: Double?
        if truth {
            var d = heading.trueHeading - heading.magneticHeading
            if d > 180 { d -= 360 } else if d < -180 { d += 360 }
            decl = d
        }
        sendHeading(truth ? heading.trueHeading : heading.magneticHeading, declination: decl, accuracy: heading.headingAccuracy)
    }

    func locationManagerShouldDisplayHeadingCalibration(_ manager: CLLocationManager) -> Bool { true }

    private func sendHeading(_ h: Double, declination: Double?, accuracy: Double) {
        let decl = declination.map { String(format: "%.1f", $0) } ?? "null"
        let js = "window.stillhereHeading&&window.stillhereHeading({h:\(String(format: "%.1f", h)),decl:\(decl),acc:\(Int(accuracy))})"
        DispatchQueue.main.async { [weak self] in self?.web?.evaluateJavaScript(js) }
    }

    private func denied() {
        manager.stopUpdatingLocation()
        last = nil
        save(["gps": "denied"])
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .notDetermined: break
        case .authorizedWhenInUse, .authorizedAlways: begin()
        default: denied()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let fix = locations.last, fix.horizontalAccuracy >= 0, fix.horizontalAccuracy < 2000 else { return }
        // Write when it moved, got sharper, or every 15 s, so "at" stays fresh without writing on every update.
        if let last, fix.distance(from: last) < 10, fix.horizontalAccuracy >= last.horizontalAccuracy - 5,
           fix.timestamp.timeIntervalSince(last.timestamp) < 15 { return }
        last = fix
        let r = { (x: Double, p: Double) in (x * p).rounded() / p }
        save(["lng": r(fix.coordinate.longitude, 1e6), "lat": r(fix.coordinate.latitude, 1e6),
              "accuracy": Int(fix.horizontalAccuracy.rounded()), "at": Int(fix.timestamp.timeIntervalSince1970), "gps": "on"])
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // kCLErrorLocationUnknown just means no fix yet; it keeps trying. Denial arrives through the authorization callback.
    }

    private func write(state: String) {
        var obj = readFile() ?? [:]
        obj["gps"] = state
        save(obj)
    }

    private func readFile() -> [String: Any]? {
        (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    private func save(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        try? FileManager.default.createDirectory(at: Shared.support, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        let json = String(decoding: data, as: UTF8.self)
        DispatchQueue.main.async { [weak self] in
            self?.web?.evaluateJavaScript("window.stillhereGPS&&window.stillhereGPS(\(json))")
        }
    }
}

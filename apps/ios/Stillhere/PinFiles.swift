// Pins in and out as GPX files (the page builds and reads the GPX itself, packages/ui/gpx.js).
// Out: the page's Share posts {name, text}; this writes the file and opens the share sheet (AirDrop, Messages, Files).
// In: a .gpx opened from AirDrop, Messages or Files (Info.plist registers the type) goes to the page's importer.

import UIKit
import WebKit

final class PinFiles: NSObject, WKScriptMessageHandler {
    static let shared = PinFiles()
    weak var web: WKWebView?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let text = body["text"] as? String,
              let web, let top = Self.top(web.window?.rootViewController) else { return }
        // A folder of its own per share, so the file keeps the name the page chose.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("share/\(UUID().uuidString)", isDirectory: true)
        let name = (body["name"] as? String).map { $0.replacingOccurrences(of: "/", with: " ") } ?? "Stillhere pins.gpx"
        let file = dir.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        } catch { return }
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = web   // iPad: a popover needs an anchor
        sheet.popoverPresentationController?.sourceRect = CGRect(x: web.bounds.midX, y: web.bounds.midY, width: 1, height: 1)
        sheet.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: dir) }
        top.present(sheet, animated: true)
    }

    private static func top(_ vc: UIViewController?) -> UIViewController? {
        var vc = vc
        while let next = vc?.presentedViewController { vc = next }
        return vc
    }

    /// A file iOS handed the app. Copies sent by AirDrop or Messages land in Documents/Inbox; they're removed once read.
    func open(_ url: URL) {
        guard url.isFileURL else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), data.count < 20_000_000 else { return }
        if url.path.contains("/Documents/Inbox/") { try? FileManager.default.removeItem(at: url) }
        deliver(String(decoding: data, as: UTF8.self), tries: 40)
    }

    /// The page may still be loading (the file can be what launched the app), so keep trying for a while.
    private func deliver(_ text: String, tries: Int) {
        guard tries > 0, let arg = try? JSONSerialization.data(withJSONObject: [text]) else { return }
        let js = "window.stillhereImportGPX?(window.stillhereImportGPX(\(String(decoding: arg, as: UTF8.self))[0]),true):false"
        guard let web else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.deliver(text, tries: tries - 1) }
            return
        }
        web.evaluateJavaScript(js) { done, _ in
            if (done as? Bool) != true {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.deliver(text, tries: tries - 1) }
            }
        }
    }
}

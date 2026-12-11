// Stillhere for iPhone: a full-screen web view around the same UI as the Mac and Windows apps.
// Everything runs inside the app process; there is no local server. See ios/README.md.

import StillhereAI
import SwiftUI
import WebKit

/// One AI for the whole app, made at launch so model downloads left running in the background reconnect.
enum Shared {
    static let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Stillhere", isDirectory: true)
    static let library = Bundle.main.resourceURL!.appendingPathComponent("library", isDirectory: true)
    static let ai: AIService = {
        #if targetEnvironment(simulator)
        let canRun = false   // MLX needs a real GPU; the Simulator's Metal can't run it
        #else
        let canRun = true
        #endif
        // apps/desktop/MAPS_URL, copied into the bundle: where state maps download from (same bucket as the desktop).
        let maps = (try? String(contentsOf: Bundle.main.url(forResource: "MAPS_URL", withExtension: nil)!, encoding: .utf8)) ?? ""
        return AIService(libraryRoot: library, database: library.appendingPathComponent("library.sqlite"),
                         models: support.appendingPathComponent("models", isDirectory: true), data: support,
                         mapsSource: maps, canRun: canRun)
    }()
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        _ = Shared.ai
        Voice.shared.prefetch()   // the speech model, so voice input works offline later
        return true
    }

    /// iOS woke the app because model or map downloads finished while it was in the background.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        if identifier == MapStore.sessionID { Shared.ai.maps.backgroundCompletion = completionHandler }
        else { Shared.ai.store.backgroundCompletion = completionHandler }
    }
}

@main
struct StillhereApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            WebView().ignoresSafeArea(.container, edges: .bottom)
                .onOpenURL { PinFiles.shared.open($0) }   // a .gpx sent to the phone
        }
        .onChange(of: phase, initial: true) { _, now in
            // GPS only while the app is on screen.
            if now == .active { Location.shared.start() } else if now == .background { Location.shared.stop() }
        }
    }
}

struct WebView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        let web = Bundle.main.resourceURL!.appendingPathComponent("web", isDirectory: true)

        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(SchemeHandler(webFolder: web, libraryFolder: Shared.library, router: Router(dataFolder: Shared.support, ai: Shared.ai)), forURLScheme: SchemeHandler.scheme)
        config.allowsInlineMediaPlayback = true
        // No page zoom: iOS otherwise zooms in on focus for text boxes under 16px (the ask box is 15px).
        // viewport-fit=cover lets the page see the home-bar space (env(safe-area-inset-bottom)) it's drawn under.
        let noZoom = "document.querySelector('meta[name=viewport]')?.setAttribute('content', 'width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no, viewport-fit=cover')"
        config.userContentController.addUserScript(WKUserScript(source: noZoom, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        // The shared UI words things for the device ("saved on this phone", "Tap") and uses the GPS for My location
        // instead of "Set location" (Location.swift); the desktop apps leave both unset.
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "phone"
        config.userContentController.addUserScript(WKUserScript(source: "window.stillhereDevice='\(device)';window.stillhereHasGPS=true;window.stillhereVoiceIn=\(Voice.canListen)", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController.add(PinFiles.shared, name: "shareFile")   // Share pins: the share sheet
        config.userContentController.add(Voice.shared, name: "voice")   // talk to it, hear answers
        config.userContentController.add(PDFReader.shared, name: "openPDF")   // cited guides, at the cited page
        #if DEBUG
        ConsoleBridge.install(on: config)
        #endif

        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.backgroundColor = .systemBackground
        view.scrollView.contentInsetAdjustmentBehavior = .never
        // The page lays itself out to fill the view and scrolls inside its own panels, like an app.
        // SwiftUI already shrinks the view above the keyboard; without this, WebKit also scrolls the
        // whole page to reveal the focused box and the top bar slides off screen.
        view.scrollView.isScrollEnabled = false
        view.scrollView.bounces = false
        view.scrollView.delegate = context.coordinator
        #if DEBUG
        view.isInspectable = true   // Safari > Develop > Simulator, for debugging the page
        #endif
        Location.shared.web = view
        PinFiles.shared.web = view
        Voice.shared.web = view
        PDFReader.shared.web = view
        view.load(URLRequest(url: SchemeHandler.start))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    func makeCoordinator() -> PinnedScroll { PinnedScroll() }
}

/// Keeps the web view's outer scroll at the top-left and turns off page zoom.
final class PinnedScroll: NSObject, UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView.contentOffset != .zero { scrollView.contentOffset = .zero }
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { nil }
}

#if DEBUG
/// Debug builds: the page's console output and uncaught errors go to the app log (filter on "[page]").
final class ConsoleBridge: NSObject, WKScriptMessageHandler {
    static func install(on config: WKWebViewConfiguration) {
        let js = """
        (function(){
          const post = (level, args) => { try { window.webkit.messageHandlers.console.postMessage(level + ' ' + Array.from(args).map(a => {
            if (a instanceof Error) return a.message + '\\n' + a.stack;
            try { return typeof a === 'string' ? a : JSON.stringify(a); } catch (e) { return String(a); } }).join(' ')); } catch (e) {} };
          for (const level of ['log', 'info', 'warn', 'error']) { const orig = console[level]; console[level] = function(){ post(level, arguments); orig.apply(console, arguments); }; }
          addEventListener('error', e => post('uncaught', [e.message + ' @ ' + e.filename + ':' + e.lineno + (e.target && e.target.src ? ' (resource ' + e.target.src + ')' : '')]), true);
          addEventListener('unhandledrejection', e => post('rejection', [e.reason]));
          addEventListener('DOMContentLoaded', () => post('info', ['DOMContentLoaded ' + location.href]));
        })();
        """
        config.userContentController.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController.add(ConsoleBridge(), name: "console")
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        NSLog("[page] %@", String(describing: message.body))
    }
}
#endif

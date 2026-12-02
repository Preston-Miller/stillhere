// Stillhere for iPhone: a full-screen web view around the same UI as the Mac and Windows apps.
// Everything runs inside the app process; there is no local server. See ios/README.md.

import SwiftUI
import WebKit

@main
struct StillhereApp: App {
    var body: some Scene {
        WindowGroup {
            WebView().ignoresSafeArea(.container, edges: .bottom)
        }
    }
}

struct WebView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Stillhere", isDirectory: true)
        let web = Bundle.main.resourceURL!.appendingPathComponent("web", isDirectory: true)

        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(SchemeHandler(webFolder: web, router: Router(dataFolder: support)), forURLScheme: SchemeHandler.scheme)
        config.allowsInlineMediaPlayback = true
        // No page zoom: iOS otherwise zooms in on focus for text boxes under 16px (the ask box is 15px).
        let noZoom = "document.querySelector('meta[name=viewport]')?.setAttribute('content', 'width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no')"
        config.userContentController.addUserScript(WKUserScript(source: noZoom, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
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

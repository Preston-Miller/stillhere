// Library PDFs on the phone. WebKit on iOS draws a PDF inside a page as its first page only and ignores #page=,
// so the page asks for this instead: {path, page, title, text} on the "openPDF" handler opens the PDF full screen
// with iOS's own viewer at the cited page, every other page a scroll away, and the cited passage marked with a
// bar in the margin when it can be found (Highlight below).

import PDFKit
import UIKit
import WebKit

final class PDFReader: NSObject, WKScriptMessageHandler {
    static let shared = PDFReader()
    weak var web: WKWebView?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let path = body["path"] as? String,
              let web, let top = Self.top(web.window?.rootViewController) else { return }
        // Same rule as /files/ in SchemeHandler: only the library's Final_Sources is reachable.
        let root = Shared.library.appendingPathComponent("Final_Sources").standardizedFileURL
        let file = Shared.library.appendingPathComponent(path).standardizedFileURL
        guard file.path.hasPrefix(root.path + "/"), let doc = PDFDocument(url: file) else { return }
        let page = max(1, (body["page"] as? Int) ?? 1)
        let title = body["title"] as? String ?? file.deletingPathExtension().lastPathComponent
        let reader = ReaderController(doc: doc, page: page, passage: body["text"] as? String ?? "", title: title)
        let nav = UINavigationController(rootViewController: reader)
        nav.modalPresentationStyle = .fullScreen
        top.present(nav, animated: true)
    }

    private static func top(_ vc: UIViewController?) -> UIViewController? {
        var vc = vc
        while let next = vc?.presentedViewController { vc = next }
        return vc
    }
}

private final class ReaderController: UIViewController {
    private let doc: PDFDocument
    private let page: Int
    private let passage: String
    private let pdf = PDFView()
    private var jumped = false

    init(doc: PDFDocument, page: Int, passage: String, title: String) {
        self.doc = doc; self.page = page; self.passage = passage
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        pdf.translatesAutoresizingMaskIntoConstraints = false
        pdf.displayMode = .singlePageContinuous
        pdf.displayDirection = .vertical
        pdf.autoScales = true
        pdf.document = doc
        view.addSubview(pdf)
        NSLayoutConstraint.activate([
            pdf.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            pdf.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            pdf.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pdf.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Jump once the view has its size, or autoScales lands on the wrong spot.
        guard !jumped, pdf.bounds.width > 0, doc.pageCount > 0 else { return }
        jumped = true
        let index = min(page, doc.pageCount) - 1
        if let (p, first) = Highlight.mark(passage, in: doc, near: index) {
            // Scroll so the marked passage starts a little below the top of the screen.
            pdf.go(to: CGRect(x: first.minX, y: first.maxY + 60, width: 1, height: 1), on: p)
        } else if let p = doc.page(at: index) {
            pdf.go(to: p)
        }
    }
}

/// Finds the cited passage in the PDF's own text and marks it with a bar in the left margin.
/// The search index and PDFKit read the same page a little differently (spacing, hyphens at line ends, running
/// headers), so both sides are compared as bare letters and digits, and the passage is found by its opening and
/// closing words rather than in full. A passage that runs onto the next page is marked on both.
enum Highlight {
    private static let anchor = 40   // letters/digits used to find each end of the passage

    /// Returns the page holding the start of the passage and the bounds of its first line.
    static func mark(_ passage: String, in doc: PDFDocument, near index: Int) -> (PDFPage, CGRect)? {
        let want = Array(norm(passage).chars)
        guard want.count >= anchor else { return nil }
        // The cited page first; the pages either side in case the numbering is off by one.
        for i in [index, index - 1, index + 1] where i >= 0 && i < doc.pageCount {
            guard let page = doc.page(at: i), let text = page.string else { continue }
            let here = norm(text)
            guard let start = findStart(want, in: here.chars) else { continue }
            var spans: [(PDFPage, NSRange)] = []
            let maxLen = want.count * 3 / 2 + 200   // a match much longer than the passage is a wrong match
            if let end = find(Array(want.suffix(anchor)), in: here.chars, from: start), end.upperBound - start <= maxLen {
                spans.append((page, range(here, start, end.upperBound)))
            } else if i + 1 < doc.pageCount, let next = doc.page(at: i + 1), let nextText = next.string {
                // Runs onto the next page: to the end of this one, then up to the closing words there.
                spans.append((page, range(here, start, here.chars.count)))
                let there = norm(nextText)
                if let end = find(Array(want.suffix(anchor)), in: there.chars, from: 0), end.upperBound <= maxLen {
                    spans.append((next, range(there, 0, end.upperBound)))
                }
            } else {
                spans.append((page, range(here, start, min(here.chars.count, start + want.count))))
            }
            var first: CGRect?
            for (p, r) in spans {
                guard let sel = p.selection(for: r) else { continue }
                let lines = sel.selectionsByLine().map { $0.bounds(for: p) }.filter { $0.width > 0 && $0.height > 0 }
                // Labels inside a figure come back as "lines" as tall as the figure; don't paint over pictures.
                let heights = lines.map(\.height).sorted()
                let usual = heights.isEmpty ? 0 : heights[heights.count / 2]
                let text = lines.filter { $0.height <= max(usual * 2.5, 20) }
                guard !text.isEmpty else { continue }
                if first == nil, p == page { first = text[0] }
                // A bar in the left margin beside the passage, leaving the text itself untouched. Lines are in
                // reading order (top down; PDF y grows upward); a big gap (a figure) starts a new bar.
                let left = text.map(\.minX).min()! - 9
                var top = text[0].maxY, bottom = text[0].minY
                func bar() {
                    let mark = PDFAnnotation(bounds: CGRect(x: left, y: bottom, width: 3.5, height: top - bottom), forType: .square, withProperties: nil)
                    let yellow = UIColor(red: 0.98, green: 0.78, blue: 0.10, alpha: 1)
                    mark.color = yellow; mark.interiorColor = yellow
                    let edge = PDFBorder(); edge.lineWidth = 0; mark.border = edge
                    p.addAnnotation(mark)
                }
                for b in text.dropFirst() {
                    if bottom - b.maxY > max(usual * 3, 24) { bar(); top = b.maxY }
                    bottom = min(bottom, b.minY); top = max(top, b.maxY)
                }
                bar()
            }
            if let first { return (page, first) }
        }
        return nil
    }

    /// The passage's opening words on the page. If they aren't there (a heading the index kept, say), try from a
    /// little further into the passage.
    private static func findStart(_ want: [Unicode.Scalar], in hay: [Unicode.Scalar]) -> Int? {
        var skip = 0
        while skip + anchor <= min(want.count, 400) {
            if let r = find(Array(want[skip..<skip + anchor]), in: hay, from: 0) { return r.lowerBound }
            skip += anchor
        }
        return nil
    }

    private static func find(_ needle: [Unicode.Scalar], in hay: [Unicode.Scalar], from: Int) -> Range<Int>? {
        guard !needle.isEmpty, hay.count >= needle.count, from <= hay.count - needle.count else { return nil }
        outer: for i in from...(hay.count - needle.count) {
            for j in 0..<needle.count where hay[i + j] != needle[j] { continue outer }
            return i..<(i + needle.count)
        }
        return nil
    }

    /// Lowercased letters and digits only, each remembering where it sits in the original (UTF-16) text.
    private struct Norm { var chars: [Unicode.Scalar] = []; var at: [Int] = [] }

    private static func norm(_ s: String) -> Norm {
        var out = Norm()
        var offset = 0
        for scalar in s.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                for l in String(scalar).lowercased().unicodeScalars { out.chars.append(l); out.at.append(offset) }
            }
            offset += scalar.utf16.count
        }
        return out
    }

    /// From normalized positions [a, b) back to a range of the page's own text.
    private static func range(_ n: Norm, _ a: Int, _ b: Int) -> NSRange {
        guard a < b, b <= n.at.count else { return NSRange(location: 0, length: 0) }
        let start = n.at[a], last = n.at[b - 1]
        return NSRange(location: start, length: last - start + 1)
    }
}

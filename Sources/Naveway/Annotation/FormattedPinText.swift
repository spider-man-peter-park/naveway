import AppKit
import SwiftUI
import WebKit

enum FormattedPinText {
    case html(HTMLPinDocument)
    case rtf(NSAttributedString, background: NSColor?)

    private static let maxBytes = 4 * 1024 * 1024

    var plainText: String? {
        switch self {
        case .html(let document): document.plainText
        case .rtf(let text, _): text.string
        }
    }

    static func read(from item: NSPasteboardItem) -> Self? {
        if let data = item.data(forType: .html), data.count <= maxBytes, let html = decodedHTML(data),
           !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let text = item.string(forType: .string).flatMap { $0.isEmpty ? nil : $0 }
            return .html(HTMLPinDocument(markup: html, plainText: text))
        }
        guard let data = item.data(forType: .rtf), data.count <= maxBytes else { return nil }
        var attributes: NSDictionary?
        guard let parsed = NSAttributedString(rtf: data, documentAttributes: &attributes), parsed.length > 0 else { return nil }
        let text = NSMutableAttributedString(attributedString: parsed)
        let range = NSRange(location: 0, length: text.length)
        text.removeAttribute(.link, range: range)
        text.enumerateAttribute(.attachment, in: range, options: .reverse) { attachment, range, _ in
            if attachment != nil { text.deleteCharacters(in: range) }
        }
        guard text.length > 0 else { return nil }
        return .rtf(text, background: attributes?[NSAttributedString.DocumentAttributeKey.backgroundColor] as? NSColor)
    }

    private static func decodedHTML(_ data: Data) -> String? {
        let encoding: String.Encoding
        if data.starts(with: [0xff, 0xfe, 0, 0]) || data.starts(with: [0, 0, 0xfe, 0xff]) {
            guard data.count.isMultiple(of: 4) else { return nil }
            encoding = .utf32
        } else if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) {
            encoding = .utf16
        } else {
            // Some editors omit the UTF-16 byte-order mark. Only infer the
            // order for a leading HTML tag or HTML whitespace paired with NUL.
            let start: Set<UInt8> = [9, 10, 12, 13, 32, 60]
            switch Array(data.prefix(2)) {
            case let pair where pair.count == 2 && start.contains(pair[0]) && pair[1] == 0: encoding = .utf16LittleEndian
            case let pair where pair.count == 2 && pair[0] == 0 && start.contains(pair[1]): encoding = .utf16BigEndian
            default: encoding = .utf8
            }
        }
        guard encoding == .utf8 || data.count.isMultiple(of: 2),
              var markup = String(data: data, encoding: encoding) else { return nil }
        if markup.first == "\u{feff}" { markup.removeFirst() }
        if markup.last == "\0" { markup.removeLast() }
        guard !markup.utf8.contains(0) else { return nil }
        return markup
    }
}

struct HTMLPinDocument {
    let markup: String
    let plainText: String?
}

struct PinTextContent: NSViewRepresentable {
    let pin: FloatingPin
    let text: NSAttributedString
    var background: NSColor? = nil

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let field = TextView(frame: scroll.contentView.bounds)
        field.pin = pin
        field.isEditable = false
        field.isSelectable = true
        field.importsGraphics = false
        field.autoresizingMask = [.width]
        field.isVerticallyResizable = true
        field.textContainer?.widthTracksTextView = true
        field.textContainerInset = NSSize(width: 8, height: 8)
        field.backgroundColor = background ?? .textBackgroundColor
        field.setAccessibilityLabel(pin.title)
        field.textStorage?.setAttributedString(text)
        scroll.documentView = field
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {}

    private final class TextView: NSTextView {
        weak var pin: FloatingPin?

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = super.menu(for: event) ?? NSMenu()
            pin?.addTextPinActions(to: menu)
            return menu
        }
    }
}

struct PinHTMLContent: NSViewRepresentable {
    let pin: FloatingPin
    let document: HTMLPinDocument

    func makeNSView(context: Context) -> PinHTMLBrowser { PinHTMLBrowser(document: document, pin: pin) }
    func updateNSView(_ view: PinHTMLBrowser, context: Context) {}
}

@MainActor
final class PinHTMLBrowser: WKWebView, WKNavigationDelegate {
    private static let policy = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'"
    private static let shell = """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(policy)">
        <style>
        :root { color-scheme: light dark; }
        body { margin: 10px; font: 14px -apple-system, sans-serif; overflow-wrap: break-word; }
        img { max-width: 100%; height: auto; }
        </style></head><body></body></html>
        """

    // Parse the clipboard in an inert document before inserting its formatted content.
    private static let render = #"""
        const clip = new DOMParser().parseFromString(policyHeader + markup, "text/html");
        clip.querySelectorAll("script, link, base, iframe, frame, object, embed, input, button, select, textarea, video, audio, svg, template").forEach(node => node.remove());
        clip.querySelectorAll("meta[http-equiv], meta[name=dns-prefetch-control]").forEach(node => node.remove());
        for (const node of clip.querySelectorAll("*")) {
            for (const attribute of Array.from(node.attributes)) {
                if (/^(on|srcdoc$)/i.test(attribute.name) || ["srcset", "href", "ping", "contenteditable", "autofocus"].includes(attribute.name)) {
                    node.removeAttribute(attribute.name);
                }
            }
            if (node.hasAttribute("src") && (node.tagName !== "IMG" || !/^data:image\/(png|jpeg|gif|webp);base64,/i.test(node.getAttribute("src")))) {
                node.removeAttribute("src");
            }
        }
        for (const key of ["style", "class", "dir", "lang"]) {
            if (clip.body.hasAttribute(key)) document.body.setAttribute(key, clip.body.getAttribute(key));
        }
        document.head.append(...clip.head.querySelectorAll("style"));
        document.body.replaceChildren(...clip.body.childNodes);
        const text = document.body.innerText;
        if (!keepFormatting || !text || text.length > 1024 * 1024 || document.body.getElementsByTagName("*").length > 10000) {
            return {text};
        }

        // Export text and computed typography only. Do not re-emit the source markup or its URLs.
        const tags = new Set("div p span pre code br blockquote ul ol li table thead tbody tr th td h1 h2 h3 h4 h5 h6".split(" "));
        const properties = ["color", "backgroundColor", "fontSize", "fontWeight", "fontStyle", "whiteSpace",
                            "textDecorationLine", "textAlign", "direction"];
        function copy(node, depth) {
            if (node.nodeType === Node.TEXT_NODE) return document.createTextNode(node.nodeValue);
            if (node.nodeType !== Node.ELEMENT_NODE || ["STYLE", "NOSCRIPT"].includes(node.tagName)) return null;
            if (depth > 80) throw Error("Too deeply nested");
            const style = getComputedStyle(node);
            if (style.display === "none" || style.visibility === "hidden") return null;
            const safe = document.createElement(node === document.body ? "div" : tags.has(node.localName) ? node.localName : "span");
            for (const p of properties) safe.style[p] = style[p];
            if (/monospace|menlo|consolas|courier/i.test(style.fontFamily)) safe.style.fontFamily = "monospace";
            for (const child of node.childNodes) {
                const next = copy(child, depth + 1);
                if (next) safe.append(next);
            }
            return safe;
        }
        try {
            const html = '<meta charset="utf-8">' + copy(document.body, 0).outerHTML;
            if (html.length <= 4 * 1024 * 1024) return {text, html};
        } catch {}
        return {text};
        """#

    private let document: HTMLPinDocument
    private weak var pin: FloatingPin?
    private var acceptsInitialNavigation = true
    private var rendersHTML = false

    init(document: HTMLPinDocument, pin: FloatingPin) {
        self.document = document
        self.pin = pin
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        super.init(frame: .zero, configuration: configuration)
        navigationDelegate = self
        allowsLinkPreview = false
        setAccessibilityLabel(pin.title)
        loadOffline()
    }

    required init?(coder: NSCoder) { nil }

    private func loadOffline() {
        let rules = #"""
            [
                {"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},
                {"trigger":{"url-filter":"^file:"},"action":{"type":"block"}},
                {"trigger":{"url-filter":"^ftp:"},"action":{"type":"block"}},
                {"trigger":{"url-filter":"^wss?:"},"action":{"type":"block"}}
            ]
            """#
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "NavewayOfflinePin-v1",
                                                                encodedContentRuleList: rules) { [weak self] list, _ in
            guard let self else { return }
            if let list {
                configuration.userContentController.add(list)
                rendersHTML = true
                loadHTMLString(Self.shell, baseURL: nil)
            } else {
                loadTextFallback()
            }
        }
    }

    private func loadTextFallback() {
        pin?.finishHTMLImage(.failure(PinTextImage.Failure.unavailable))
        acceptsInitialNavigation = true
        rendersHTML = false
        let text = document.plainText ?? NavewayPreferences.shared.text("Formatted clipboard text could not be displayed.")
        let escaped = text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        loadHTMLString(Self.shell.replacingOccurrences(of: "<body></body>", with: "<body><pre>\(escaped)</pre></body>"), baseURL: nil)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard acceptsInitialNavigation, action.navigationType == .other,
              action.targetFrame?.isMainFrame == true, action.request.url?.absoluteString == "about:blank" else {
            decisionHandler(.cancel)
            return
        }
        acceptsInitialNavigation = false
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard rendersHTML else { return }
        rendersHTML = false
        Task { [weak self] in
            guard let self else { return }
            do {
                let header = "<meta http-equiv=\"Content-Security-Policy\" content=\"\(Self.policy)\">"
                let args: [String: Any] = ["markup": document.markup, "policyHeader": header,
                                           "keepFormatting": pin?.textOptions.ignoreFormatting != true]
                let result = try await callAsyncJavaScript(Self.render, arguments: args, in: nil, contentWorld: .defaultClient)
                guard let payload = result as? [String: String], let text = payload["text"] else {
                    loadTextFallback()
                    return
                }
                pin?.receiveHTMLText(text, formattedHTML: payload["html"])
                if let pin, pin.awaitingHTMLImage { await captureTextImage(for: pin) }
            } catch { loadTextFallback() }
        }
    }

    private func captureTextImage(for pin: FloatingPin) async {
        let measure = """
            await document.fonts.ready;
            await Promise.all(Array.from(document.images, img => img.decode().catch(() => {})));
            const sheet = document.createElement("style");
            sheet.textContent = `
                html, body { margin: 0 !important; height: auto !important; min-height: 0 !important; }
                body { display: flow-root !important; box-sizing: content-box !important;
                    padding: ${margin}px !important; width: max-content !important; max-width: ${width}px !important;
                    overflow-wrap: anywhere !important; }
                pre { white-space: pre-wrap !important; }
            `;
            globalThis.pinCaptureStyle = sheet;
            document.head.append(sheet);
            const body = document.body, rect = body.getBoundingClientRect();
            return [Math.ceil(Math.max(rect.width, body.scrollWidth)), Math.ceil(Math.max(rect.height, body.scrollHeight))];
            """
        let originalSize = frame.size
        do {
            let args = ["width": pin.textOptions.width, "margin": pin.textOptions.margin]
            let dimensions = try await callAsyncJavaScript(measure, arguments: args, in: nil, contentWorld: .defaultClient)
            guard pin.awaitingHTMLImage else { return }
            guard let values = dimensions as? [NSNumber], values.count == 2 else { throw PinTextImage.Failure.unavailable }
            let size = NSSize(width: values[0].doubleValue, height: values[1].doubleValue)
            try PinTextImage.checkSize(size)
            // WebKit leaves the portion outside its viewport blank even for an explicit snapshot rect.
            setFrameSize(size)
            let verify = """
                const body = document.body, rect = body.getBoundingClientRect();
                return innerHeight >= height && innerWidth >= width &&
                    Math.max(rect.height, body.scrollHeight) <= height && Math.max(rect.width, body.scrollWidth) <= width;
                """
            let viewport = ["width": size.width, "height": size.height]
            let fits = try await callAsyncJavaScript(verify, arguments: viewport, in: nil, contentWorld: .defaultClient)
            guard fits as? Bool == true else { throw PinTextImage.Failure.unavailable }
            let configuration = WKSnapshotConfiguration()
            configuration.rect = NSRect(origin: .zero, size: size)
            let image = try await takeSnapshot(configuration: configuration)
            guard frame.size == size, image.size == size else { throw PinTextImage.Failure.unavailable }
            pin.finishHTMLImage(.success(image))
        } catch {
            setFrameSize(originalSize)
            _ = try? await callAsyncJavaScript("globalThis.pinCaptureStyle?.remove()", arguments: [:],
                                              in: nil, contentWorld: .defaultClient)
            pin.finishHTMLImage(.failure(error))
        }
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        pin?.addTextPinActions(to: menu)
    }
}

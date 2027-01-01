import CorePrimitives
import REEDCore
import SwiftUI
import WebKit
import REEDDesignSystem

enum CropPhase: Equatable {
    case loading
    case shown(CGFloat)
    case failed(String, source: URL?)

    @MainActor
    @ViewBuilder
    func notice(openURL: OpenURLAction) -> some View {
        switch self {
        case .loading:
            REEDLoadingView()
        case .shown:
            EmptyView()
        case let .failed(message, source):
            REEDStateMessage(
                "Interactive View Unavailable",
                systemImage: "exclamationmark.triangle",
                message: message,
                placement: .embedded
            ) {
                if let source {
                    Button("Open Original", systemImage: "arrow.up.right") {
                        openURL(source)
                    }
                    .reedSystemButton(prominent: true)
                }
            }
        }
    }
}

struct LiveCropView: View {
    let url: URL
    let selector: String?
    @Environment(\.openURL) private var openURL
    @State private var phase = CropPhase.loading
    private static var shownHeights: [String: CGFloat] = [:]
    private static var shownHeightOrder: [String] = []
    static let maxCachedHeights = 200

    static func cacheHeight(_ value: CGFloat, for key: String) {
        if shownHeights[key] == nil {
            shownHeightOrder.append(key)
        }
        shownHeights[key] = value
        while shownHeightOrder.count > maxCachedHeights {
            let evictedKey = shownHeightOrder.removeFirst()
            shownHeights.removeValue(forKey: evictedKey)
        }
    }

    static func cachedHeight(for key: String) -> CGFloat? {
        shownHeights[key]
    }

    static func clearHeightCache() {
        shownHeights.removeAll()
        shownHeightOrder.removeAll()
    }

    var body: some View {
        ZStack {
            LiveCropWebView(url: url, selector: selector, phase: $phase)
                .frame(height: height ?? 0)
                .opacity(isShown ? 1 : 0)

            phase.notice(openURL: openURL)
        }
        .frame(height: height)
        .clipShape(.rect(cornerRadius: REEDRadius.plate, style: .continuous))
        .reedSurface(.plate(cornerRadius: REEDRadius.plate))
        .onChange(of: phase) {
            if case let .shown(measuredHeight) = phase {
                Self.cacheHeight(measuredHeight, for: cacheKey)
            }
        }
    }

    private var cacheKey: String {
        url.absoluteString + "#" + (selector ?? "")
    }

    private var isShown: Bool {
        if case .shown = phase {
            return true
        }
        return false
    }

    private var height: CGFloat? {
        switch phase {
        case let .shown(measuredHeight):
            return max(measuredHeight, 44)
        case .loading:
            return Self.shownHeights[cacheKey].map { max($0, 44) } ?? REEDMetrics.embedHeight
        case .failed:
            return nil
        }
    }
}

struct LiveCropWebView: UIViewRepresentable {
    struct LoadedTarget: Equatable {
        let url: URL
        let selector: String?

        func failure(_ message: String) -> CropPhase {
            .failed(message, source: url.isFileURL ? nil : url)
        }
    }

    let url: URL
    let selector: String?
    @Binding var phase: CropPhase

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.userContentController.add(context.coordinator, name: "crop")

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.scrollView.bounces = false
        webView.scrollView.isDirectionalLockEnabled = true
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.isOpaque = false
        context.coordinator.start(url, selector: selector, in: webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.onPhase = {
            phase = $0
        }

        let loadedTarget = LoadedTarget(url: url, selector: selector)
        guard context.coordinator.loaded != loadedTarget else {
            return
        }

        context.coordinator.start(url, selector: selector, in: webView)
        Task { @MainActor in
            phase = .loading
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "crop")
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var loaded: LoadedTarget?
        var onPhase: ((CropPhase) -> Void)?
        private var generation = EpochFence()
        private var activeNavigation: WKNavigation?

        func start(_ url: URL, selector: String?, in webView: WKWebView) {
            loaded = LoadedTarget(url: url, selector: selector)
            let nextGeneration = generation.next()
            let contentController = webView.configuration.userContentController
            contentController.removeAllUserScripts()
            contentController.addUserScript(
                WKUserScript(
                    source: Self.script(selector: selector, generation: nextGeneration),
                    injectionTime: .atDocumentEnd,
                    forMainFrameOnly: true
                )
            )

            if url.isFileURL {
                activeNavigation = webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
            } else {
                activeNavigation = webView.load(URLRequest(url: url))
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            failed(navigation, error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            failed(navigation, error)
        }

        private func failed(_ failedNavigation: WKNavigation?, _ error: Error) {
            guard let loaded, let activeNavigation, failedNavigation === activeNavigation else {
                return
            }
            onPhase?(loaded.failure(error.localizedDescription))
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            navigationAction.navigationType == .linkActivated ? .cancel : .allow
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let messageBody = message.body as? [String: Any] else {
                return
            }
            guard let loaded, generation.accepts(messageBody["generation"] as? Int) else {
                return
            }
            if messageBody["kind"] as? String == "missing" {
                onPhase?(loaded.failure("The figure is not on this page."))
                return
            }
            let measuredHeight = messageBody["height"] as? Double
                ?? (messageBody["height"] as? Int).map(Double.init)
            if let measuredHeight, measuredHeight > 0 {
                onPhase?(.shown(CGFloat(measuredHeight)))
            }
        }

        static func script(selector: String?, generation: Int) -> String {
            let encodedSelector = (try? JSONEncoder().encode(selector)) ?? Data("null".utf8)
            let selectorLiteral = String(decoding: encodedSelector, as: UTF8.self)
            let paddingPixels = Int(REEDMetrics.cardPadding)
            return """
            (function crop() {
              const selector = \(selectorLiteral);
              const generation = \(generation);
              const pad = \(paddingPixels);
              let lastHeight = -1;
              function report(height) {
                const rounded = Math.ceil(height);
                if (rounded <= 0 || Math.abs(rounded - lastHeight) < 1) return;
                lastHeight = rounded;
                window.webkit.messageHandlers.crop.postMessage({kind: "height", height: rounded, generation: generation});
              }
              if (!selector) {
                if (location.protocol === "file:" && !document.querySelector('meta[name="viewport"]')) {
                  const viewport = document.createElement("meta");
                  viewport.name = "viewport";
                  viewport.content = "width=device-width, initial-scale=1";
                  document.head.append(viewport);
                }
                if (location.protocol === "file:") {
                  document.body.style.setProperty("box-sizing", "border-box", "important");
                  document.body.style.setProperty("padding", pad + "px", "important");
                  document.body.style.setProperty("margin", "0", "important");
                }
                if (location.protocol === "file:" && document.compatMode === "BackCompat") {
                  document.body.style.height = "fit-content";
                }
                const page = () => report(document.body.getBoundingClientRect().height);
                page();
                if (window.ResizeObserver) new ResizeObserver(page).observe(document.body);
                return;
              }
              function attach(target) {
                const keep = new Set();
                let node = target;
                while (node) {
                  keep.add(node);
                  node = node.parentElement;
                }
                for (const el of document.body.querySelectorAll("*")) {
                  if (keep.has(el) || target.contains(el)) continue;
                  el.style.setProperty("display", "none", "important");
                }
                node = target.parentElement;
                while (node) {
                  node.style.setProperty("margin", "0", "important");
                  node.style.setProperty("padding", "0", "important");
                  node.style.setProperty("border", "0", "important");
                  node.style.setProperty("min-height", "0", "important");
                  node = node.parentElement;
                }
                document.body.style.setProperty("box-sizing", "border-box", "important");
                document.body.style.setProperty("padding", pad + "px", "important");
                function fit() {
                  const box = target.getBoundingClientRect();
                  const available = Math.max((document.documentElement.clientWidth || box.width) - pad * 2, 1);
                  const scale = box.width > available && box.width > 0 ? available / box.width : 1;
                  target.style.transformOrigin = "top left";
                  target.style.transform = scale < 1 ? "scale(" + scale + ")" : "";
                  report(target.getBoundingClientRect().height + pad * 2);
                }
                fit();
                if (window.ResizeObserver) new ResizeObserver(fit).observe(target);
              }
              const initialTarget = document.querySelector(selector);
              if (initialTarget) {
                attach(initialTarget);
                return;
              }
              let finished = false;
              let observer = null;
              let timer = null;
              function cleanup() {
                finished = true;
                if (observer) {
                  observer.disconnect();
                  observer = null;
                }
                if (timer !== null) {
                  clearTimeout(timer);
                  timer = null;
                }
              }
              function tryFind() {
                if (finished) return true;
                const found = document.querySelector(selector);
                if (found) {
                  cleanup();
                  attach(found);
                  return true;
                }
                return false;
              }
              function startWait() {
                if (tryFind()) return;
                if (window.MutationObserver) {
                  observer = new MutationObserver(tryFind);
                  observer.observe(document.documentElement, {
                    childList: true,
                    subtree: true,
                    attributes: true,
                    attributeFilter: ["id", "class"]
                  });
                }
                timer = setTimeout(() => {
                  if (tryFind()) return;
                  cleanup();
                  window.webkit.messageHandlers.crop.postMessage({kind: "missing", generation: generation});
                }, 2500);
              }
              if (document.readyState !== "complete") {
                window.addEventListener("load", startWait, {once: true});
              } else {
                startWait();
              }
            })();
            """
        }
    }
}

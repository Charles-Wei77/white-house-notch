import AppKit
import SwiftUI
import WebKit

/// A standing order's writings, opened from 例行公事: its issues down the side, the chosen one
/// laid out as a page. `[[links]]` open in place; web links go to the browser.
struct ReadingRequest: Identifiable, Equatable {
    let shelf: ReadingShelf
    let title: String
    var id: String { shelf.id }
}

/// One note as the page shows it.
struct ReadingPage: Equatable {
    let url: URL
    let kicker: String
    let markdown: String
}

@MainActor
final class ReadingRoomModel: ObservableObject {
    let request: ReadingRequest
    @Published private(set) var issues: [ReadingIssue] = []
    @Published private(set) var loaded = false
    @Published private(set) var page: ReadingPage?
    /// Notes reached by a link, to go back to.
    @Published private(set) var trail: [URL] = []
    @Published private(set) var missing: String?

    private var index: VaultIndex?

    init(request: ReadingRequest) {
        self.request = request
    }

    func load() async {
        let shelf = request.shelf
        issues = await Task.detached { shelf.issues() }.value
        loaded = true
        var first = issues.first
        #if DEBUG
        // `--white-house-read-note <words>`: opens the issue whose file name has these words.
        if let words = Self.argument("--white-house-read-note") {
            first = issues.first { $0.url.lastPathComponent.contains(words) } ?? first
        }
        #endif
        if let first { await show(first.url) }
    }

    nonisolated static func argument(_ flag: String) -> String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    func select(_ issue: ReadingIssue) async {
        trail = []
        await show(issue.url)
    }

    func back() async {
        guard let previous = trail.popLast() else { return }
        await show(previous)
    }

    /// A `[[link]]` in the page: the note it names, wherever it is in the vault.
    func follow(_ name: String) async {
        let shelf = request.shelf
        let cached = index
        let (found, built) = await Task.detached { () -> (URL?, VaultIndex) in
            let index = cached ?? VaultIndex(vault: shelf.vault ?? shelf.folder)
            return (index.find(name), index)
        }.value
        index = built
        guard let found, found.pathExtension == "md" else {
            missing = "找不到「\(name)」"
            Task { try? await Task.sleep(for: .seconds(2.5)); self.missing = nil }
            return
        }
        // Clicked twice, the first is still on its way: the page left is one step, not two.
        if let current = page?.url, current != found, trail.last != current { trail.append(current) }
        await show(found)
    }

    private func show(_ url: URL) async {
        let shelf = request.shelf
        let cached = index
        let title = request.title
        let (page, built) = await Task.detached { () -> (ReadingPage?, VaultIndex?) in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return (nil, cached) }
            var index = cached
            let markdown = ReadingDocument.prepare(text, at: url) { name in
                if index == nil { index = VaultIndex(vault: shelf.vault ?? shelf.folder) }
                return index?.find(name)
            }
            let issue = ReadingIssue(url: url)
            let inShelf = url.deletingLastPathComponent().standardizedFileURL == shelf.folder.standardizedFileURL
            let kicker = inShelf ? "\(title) · \(issue.day)" : url.deletingLastPathComponent().lastPathComponent
            return (ReadingPage(url: url, kicker: kicker, markdown: markdown), index)
        }.value
        if let built { index = built }
        self.page = page
    }
}

struct ReadingRoom: View {
    @StateObject private var model: ReadingRoomModel
    let onClose: () -> Void

    init(request: ReadingRequest, onClose: @escaping () -> Void) {
        _model = StateObject(wrappedValue: ReadingRoomModel(request: request))
        self.onClose = onClose
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Rectangle().fill(BriefPalette.rule).frame(height: 1)
            HStack(spacing: 0) {
                IssueList(issues: model.issues, loaded: model.loaded,
                          current: model.trail.isEmpty ? model.page?.url : nil) { issue in
                    Task { await model.select(issue) }
                }
                .frame(width: 290)
                .clipped()
                Rectangle().fill(BriefPalette.rule).frame(width: 1)
                ZStack {
                    if let page = model.page {
                        ReadingWebView(page: page, roots: roots) { name in
                            Task { await model.follow(name) }
                        }
                    } else if model.loaded {
                        Text(model.issues.isEmpty ? "这里还没有文章" : "")
                            .font(.system(size: 13))
                            .foregroundStyle(BriefPalette.muted)
                    }
                    if let missing = model.missing {
                        VStack {
                            Spacer()
                            Text(missing)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(BriefPalette.ivory)
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .background(Capsule().fill(BriefPalette.navy))
                                .padding(.bottom, 24)
                        }
                        .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(BriefPalette.paper)
        .animation(.easeOut(duration: 0.2), value: model.missing)
        .task { await model.load() }
        .background {
            Button("", action: onClose).keyboardShortcut(.cancelAction).hidden()
        }
    }

    private var roots: [URL] {
        [model.request.shelf.vault, model.request.shelf.folder].compactMap { $0 }
    }

    private var topBar: some View {
        HStack(spacing: 14) {
            Button(action: onClose) {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                    Text("简报")
                }
            }
            .buttonStyle(BriefButtonStyle(kind: .secondary, compact: true))
            .focusEffectDisabled()
            if !model.trail.isEmpty {
                Button {
                    Task { await model.back() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.uturn.backward").font(.system(size: 10.5, weight: .semibold))
                        Text("上一篇")
                    }
                }
                .buttonStyle(BriefButtonStyle(kind: .quiet, compact: true))
            }
            // The bar's empty part drags the window. Never under a button: the drag area is a
            // native view and would take the button's clicks.
            ZStack(alignment: .leading) {
                WindowDragArea()
                Text(model.request.title)
                    .font(BriefFont.serif(15, .semibold))
                    .foregroundStyle(BriefPalette.ink)
                    .lineLimit(1)
                    .allowsHitTesting(false)
            }
        }
        .padding(.leading, 92)
        .padding(.trailing, 20)
        .frame(height: PresidentsBriefView.titleBarHeight)
    }
}

private struct IssueList: View {
    let issues: [ReadingIssue]
    let loaded: Bool
    let current: URL?
    let onSelect: (ReadingIssue) -> Void

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 2) {
                if !loaded {
                    ProgressView().controlSize(.small).padding(20)
                }
                ForEach(issues) { issue in
                    IssueRow(issue: issue, selected: issue.url == current) { onSelect(issue) }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 12)
        }
        .scrollIndicators(.automatic)
        .background(BriefPalette.well)
    }
}

private struct IssueRow: View {
    let issue: ReadingIssue
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                Text(issue.day)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(selected ? BriefPalette.goldInk : BriefPalette.faint)
                Text(issue.title)
                    .font(BriefFont.serif(13.5, selected ? .semibold : .regular))
                    .foregroundStyle(BriefPalette.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? BriefPalette.card : hovering ? BriefPalette.hover : .clear)
            )
            .overlay(alignment: .leading) {
                if selected {
                    Capsule().fill(BriefPalette.gold).frame(width: 3).padding(.vertical, 9)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - The page

/// The note laid out by marked (bundled, `Resources/Reading`) in a web view whose own scripts
/// are off: only the app's renderer runs, so a script inside a note never does.
private struct ReadingWebView: NSViewRepresentable {
    let page: ReadingPage
    let roots: [URL]
    let onNote: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(renderer: Self.renderer) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(context.coordinator.files, forURLScheme: ReadingDocument.fileScheme)
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        view.allowsMagnification = true
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.onNote = onNote
        context.coordinator.files.roots = roots
        guard context.coordinator.shown != page else { return }
        context.coordinator.shown = page
        view.loadHTMLString(Self.html(for: page), baseURL: nil)
    }

    /// marked, then the renderer that turns Obsidian's callouts into boxes. It runs from the app;
    /// the page's own scripts stay off.
    private static let renderer: String? = {
        guard let url = Bundle.main.url(forResource: "marked.min", withExtension: "js"),
              let marked = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return marked + "\n" + render
    }()

    /// Draws ```mermaid blocks; loaded only for a page that has one.
    fileprivate static let mermaid: String? = Bundle.main.url(forResource: "mermaid.min", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    private static let render = #"""
    // CommonMark closes ** after a quotation mark, % or a bracket only before a space or more
    // punctuation. Chinese has neither there: 109 of 213 notes showed the marks, and the words up
    // to the next pair in bold instead (2026-12-25). Here a ** pairs with the next one.
    marked.use({ extensions: [{
      name: 'strong', level: 'inline',
      start: function (src) { var i = src.indexOf('**'); return i < 0 ? undefined : i; },
      tokenizer: function (src) {
        var m = /^\*\*(?![\s*])((?:`[^`]*`|\\[\s\S]|\*(?!\*)|[^*`\\])+?)\*\*(?!\*)/.exec(src);
        if (m && /\S$/.test(m[1])) return { type: 'strong', raw: m[0], text: m[1], tokens: this.lexer.inlineTokens(m[1]) };
      }
    }] });
    window.readingRoomRender = function (markdown) {
      var doc = document.getElementById('doc');
      if (!doc || typeof marked === 'undefined') return;
      marked.setOptions({ gfm: true, breaks: true, headerIds: false, mangle: false });
      doc.innerHTML = marked.parse(markdown);
      var kinds = { tip: 'green', success: 'green', check: 'green', done: 'green', hint: 'green',
        warning: 'red', caution: 'red', attention: 'red', danger: 'red', error: 'red', bug: 'red', failure: 'red',
        question: 'gold', help: 'gold', faq: 'gold', example: 'gold', todo: 'gold',
        quote: 'grey', cite: 'grey' };
      doc.querySelectorAll('blockquote').forEach(function (quote) {
        var first = quote.firstElementChild;
        if (!first || first.tagName !== 'P') return;
        var m = first.innerHTML.match(/^\[!([\w-]+)\][+-]?[ \t]*(.*?)(?:<br\s*\/?>\s*|\n|$)/i);
        if (!m) return;
        var type = m[1].toLowerCase();
        first.innerHTML = first.innerHTML.slice(m[0].length);
        if (!first.innerHTML.trim()) first.remove();
        var box = document.createElement('div');
        box.className = 'callout callout-' + (kinds[type] || 'blue');
        var title = document.createElement('div');
        title.className = 'callout-title';
        title.innerHTML = m[2] || type;
        var body = document.createElement('div');
        body.className = 'callout-body';
        while (quote.firstChild) body.appendChild(quote.firstChild);
        box.appendChild(title);
        if (body.textContent.trim() || body.querySelector('img,table')) box.appendChild(body);
        quote.replaceWith(box);
      });
      doc.querySelectorAll('img').forEach(function (img) {
        var w = (img.getAttribute('src') || '').match(/#w=(\d+)$/);
        if (w) img.style.width = w[1] + 'px';
      });
      doc.querySelectorAll('table').forEach(function (table) {
        var wrap = document.createElement('div');
        wrap.className = 'table-wrap';
        table.replaceWith(wrap);
        wrap.appendChild(table);
      });
      var diagrams = doc.querySelectorAll('pre > code.language-mermaid');
      diagrams.forEach(function (code) {
        var pre = code.parentNode;
        pre.className = 'mermaid';
        pre.textContent = code.textContent;
      });
      return diagrams.length;
    };
    window.readingRoomDiagrams = async function () {
      var dark = window.matchMedia('(prefers-color-scheme: dark)').matches;
      // The brief's own paper, ink and gold, not mermaid's greys.
      var colors = dark
        ? { background: '#14243c', primaryColor: '#182a45', primaryBorderColor: '#d9c18f', primaryTextColor: '#f1ebdf',
            secondaryColor: '#1c3150', tertiaryColor: '#101f35', lineColor: '#98a3b6', textColor: '#d4d9e2',
            clusterBkg: '#101f35', clusterBorder: '#263a59', edgeLabelBackground: '#14243c' }
        : { background: '#fffdf8', primaryColor: '#fffdf8', primaryBorderColor: '#b08d4c', primaryTextColor: '#1d2433',
            secondaryColor: '#efe8da', tertiaryColor: '#f8f3e8', lineColor: '#6f6a5e', textColor: '#3b3a36',
            clusterBkg: '#f8f3e8', clusterBorder: '#e4dccb', edgeLabelBackground: '#fffdf8' };
      colors.fontFamily = '-apple-system, "PingFang SC", sans-serif';
      colors.fontSize = '14px';
      // At their own size; a wide one shrinks to 60% at most, then scrolls sideways in its box.
      var natural = { useMaxWidth: false };
      mermaid.initialize({ startOnLoad: false, securityLevel: 'strict', theme: 'base', themeVariables: colors,
        flowchart: natural, sequence: natural, gantt: natural, class: natural, state: natural, er: natural,
        journey: natural, timeline: natural, mindmap: natural, pie: natural, quadrantChart: natural,
        xyChart: natural, block: natural });
      var nodes = document.querySelectorAll('#doc pre.mermaid');
      for (var i = 0; i < nodes.length; i++) {
        var id = 'reading-diagram-' + i;
        try {
          var out = await mermaid.render(id, nodes[i].textContent);
          var box = document.createElement('div');
          box.className = 'diagram';
          box.innerHTML = out.svg;
          nodes[i].replaceWith(box);
          var svg = box.querySelector('svg');
          var room = box.clientWidth - 32;
          var width = svg ? svg.getBoundingClientRect().width : 0;
          // The height follows the width (height: auto).
          if (svg && width > room) svg.style.width = (width * Math.max(room / width, 0.6)) + 'px';
        } catch (e) {
          // A diagram mermaid can't read stays as its code.
          var stray = document.getElementById('d' + id);
          if (stray) stray.remove();
        }
      }
    };
    """#

    private static func html(for page: ReadingPage) -> String {
        let kicker = page.kicker.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        return """
        <!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src https: http: data: \(ReadingDocument.fileScheme):; style-src 'unsafe-inline'">
        <style>\(css)</style></head><body>
        <article class="sheet"><div class="kicker">\(kicker)</div><div id="doc"></div></article>
        </body></html>
        """
    }

    private static let css = """
    :root { --paper:#f6f1e6; --card:#fffdf8; --well:#f8f3e8; --ink:#1d2433; --body:#3b3a36; --muted:#6f6a5e;
      --faint:#9a9384; --rule:#e4dccb; --soft:#efe8da; --gold:#b08d4c; --goldink:#8e6f36; --link:#34548f;
      --green:#2f7a52; --greenbg:#eef6f0; --red:#9b2335; --redbg:#fbf1f1; --blue:#34548f; --bluebg:#eef2f9;
      --goldbg:#f8f1e1; --grey:#6f6a5e; --greybg:#f3efe6; color-scheme: light dark; }
    @media (prefers-color-scheme: dark) {
      :root { --paper:#0d1a2e; --card:#14243c; --well:#101f35; --ink:#f1ebdf; --body:#d4d9e2; --muted:#98a3b6;
        --faint:#6f7b90; --rule:#263a59; --soft:#1d2f4b; --goldink:#d9c18f; --link:#86a6e6;
        --green:#5cc08a; --greenbg:#15302d; --red:#e4606f; --redbg:#2a1a28; --blue:#86a6e6; --bluebg:#16294a;
        --goldbg:#2a2619; --grey:#98a3b6; --greybg:#18283f; }
    }
    html { background: var(--paper); }
    body { margin: 0; padding: 36px 40px 64px; font: 15px/1.78 -apple-system, "PingFang SC", sans-serif;
      color: var(--body); -webkit-font-smoothing: antialiased; }
    .sheet { max-width: 820px; margin: 0 auto; background: var(--card); border: 1px solid var(--rule);
      border-radius: 14px; padding: 44px 60px 56px; box-shadow: 0 1px 2px rgba(14,35,64,.06); }
    .kicker { font-size: 12px; letter-spacing: .04em; color: var(--goldink); font-weight: 600;
      padding-bottom: 14px; border-bottom: 1px solid var(--gold); margin-bottom: 26px; }
    h1, h2, h3, h4 { font-family: "New York", "Songti SC", serif; color: var(--ink); line-height: 1.35; }
    h1 { font-size: 29px; margin: 0 0 22px; }
    h2 { font-size: 21px; margin: 40px 0 14px; padding-bottom: 8px; border-bottom: 1px solid var(--rule); }
    h3 { font-size: 17.5px; margin: 30px 0 10px; }
    h4 { font-size: 15.5px; margin: 24px 0 8px; }
    p { margin: 0 0 14px; }
    a { color: var(--link); text-decoration: none; border-bottom: 1px solid color-mix(in srgb, var(--link) 35%, transparent); }
    a[href^="wh-note:"] { color: var(--goldink); border-bottom-color: color-mix(in srgb, var(--goldink) 40%, transparent); }
    strong { color: var(--ink); }
    ul, ol { padding-left: 1.5em; margin: 0 0 14px; }
    li { margin: 3px 0; }
    li > ul, li > ol { margin: 4px 0; }
    hr { border: 0; border-top: 1px solid var(--rule); margin: 32px 0; }
    blockquote { margin: 0 0 16px; padding: 2px 0 2px 16px; border-left: 3px solid var(--rule); color: var(--muted); }
    blockquote p:last-child { margin-bottom: 0; }
    code { font: 12.5px/1.5 "SF Mono", Menlo, monospace; background: var(--well); border: 1px solid var(--soft);
      border-radius: 4px; padding: 1px 5px; }
    pre { background: var(--well); border: 1px solid var(--rule); border-radius: 8px; padding: 14px 16px;
      overflow-x: auto; margin: 0 0 16px; }
    pre code { background: none; border: 0; padding: 0; }
    img { max-width: 100%; height: auto; border-radius: 6px; display: block; margin: 8px auto; }
    /* A long address breaks rather than widen the page. Not `anywhere`: a table then takes a column
       for as narrow as one character, and cuts its words and numbers in two. */
    #doc { overflow-wrap: break-word; }
    #doc th, #doc td { min-width: 4em; }
    .table-wrap { overflow-x: auto; margin: 0 0 18px; border: 1px solid var(--rule); border-radius: 8px; }
    table { border-collapse: collapse; width: 100%; font-size: 13.5px; line-height: 1.6; }
    th { background: var(--well); color: var(--ink); font-weight: 600; }
    th:not([align]) { text-align: left; }
    th, td { padding: 8px 12px; border-bottom: 1px solid var(--soft); vertical-align: top; }
    th + th, td + td { border-left: 1px solid var(--soft); }
    tr:last-child td { border-bottom: 0; }
    .callout { border-left: 3px solid var(--c); background: var(--cbg); border-radius: 0 8px 8px 0;
      padding: 12px 18px; margin: 0 0 18px; }
    .callout-title { font-weight: 600; color: var(--c); margin-bottom: 6px; }
    .callout-body > :last-child { margin-bottom: 0; }
    .callout .table-wrap { background: var(--card); }
    .callout-green { --c: var(--green); --cbg: var(--greenbg); }
    .callout-red { --c: var(--red); --cbg: var(--redbg); }
    .callout-blue { --c: var(--blue); --cbg: var(--bluebg); }
    .callout-gold { --c: var(--goldink); --cbg: var(--goldbg); }
    .callout-grey { --c: var(--grey); --cbg: var(--greybg); }
    .diagram { margin: 4px 0 18px; padding: 16px; background: var(--well); border: 1px solid var(--rule);
      border-radius: 8px; overflow-x: auto; overflow-wrap: normal; }
    .diagram svg { max-width: none; height: auto; display: block; margin: 0 auto; }
    input[type=checkbox] { margin-right: 6px; }
    details { margin: 0 0 14px; }
    summary { cursor: pointer; color: var(--ink); font-weight: 600; }
    """

    final class Coordinator: NSObject, WKNavigationDelegate {
        let files = LocalFiles()
        let renderer: String?
        var shown: ReadingPage?
        var onNote: (String) -> Void = { _ in }

        init(renderer: String?) {
            self.renderer = renderer
        }

        /// A page loaded from a string has no address, and WebKit puts no user scripts into
        /// one; and with the page's scripts off, a data block in it is gone too. So the
        /// renderer and the note's text go in from here once the page is there.
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let renderer, let markdown = shown?.markdown else { return }
            Task { @MainActor in
                do {
                    // The scripts end on a plain value: a function or object as the last result
                    // makes WebKit report a failure, though the script ran.
                    _ = try await webView.evaluateJavaScript(renderer + "\n;true")
                    let diagrams = try await webView.callAsyncJavaScript(
                        "return readingRoomRender(markdown)", arguments: ["markdown": markdown],
                        in: nil, contentWorld: .page) as? Int ?? 0
                    // mermaid is 5 MB: only pages with a diagram load it.
                    if diagrams > 0, let mermaid = ReadingWebView.mermaid {
                        _ = try await webView.evaluateJavaScript(mermaid + "\n;true")
                        _ = try await webView.callAsyncJavaScript("await readingRoomDiagrams()", arguments: [:],
                                                                  in: nil, contentWorld: .page)
                    }
                } catch {
                    NSLog("reading room: %@", error.localizedDescription)
                }
                #if DEBUG
                // `--white-house-read-at <words>`: scrolled to the first heading or block with these words.
                if let words = ReadingRoomModel.argument("--white-house-read-at") {
                    _ = try? await webView.callAsyncJavaScript(
                        "await new Promise(r => setTimeout(r, 1500)); var all = [...document.querySelectorAll('#doc h1, #doc h2, #doc h3, #doc h4'), ...document.querySelectorAll('#doc > *')]; var e = all.find(x => x.textContent.includes(words)); if (e) e.scrollIntoView();",
                        arguments: ["words": words], in: nil, contentWorld: .page)
                }
                #endif
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url else { return decisionHandler(.cancel) }
            switch ReadingDocument.route(url, clicked: action.navigationType == .linkActivated) {
            case .load: decisionHandler(.allow)
            case .note(let name): onNote(name); decisionHandler(.cancel)
            case .browser: NSWorkspace.shared.open(url); decisionHandler(.cancel)
            case .ignore: decisionHandler(.cancel)
            }
        }
    }

    /// Serves the notes' own pictures, from their vault or folder only.
    final class LocalFiles: NSObject, WKURLSchemeHandler {
        var roots: [URL] = []

        func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
            guard let url = task.request.url, let path = ReadingDocument.filePath(of: url) else {
                return task.didFailWithError(URLError(.badURL))
            }
            let file = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
            let inside = roots.contains { root in
                file.path.hasPrefix(root.standardizedFileURL.resolvingSymlinksInPath().path + "/")
            }
            guard inside, let data = try? Data(contentsOf: file) else {
                return task.didFailWithError(URLError(.fileDoesNotExist))
            }
            let types = ["svg": "image/svg+xml", "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg",
                         "gif": "image/gif", "webp": "image/webp", "avif": "image/avif", "bmp": "image/bmp"]
            let type = types[file.pathExtension.lowercased()] ?? "application/octet-stream"
            task.didReceive(URLResponse(url: url, mimeType: type, expectedContentLength: data.count, textEncodingName: nil))
            task.didReceive(data)
            task.didFinish()
        }

        func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
    }
}


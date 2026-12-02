import AppKit
import UniformTypeIdentifiers
import WebKit

let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn", "txt"]
let htmlExtensions: Set<String> = ["html", "htm"]
let supportedExtensions: Set<String> = markdownExtensions.union(htmlExtensions)

enum Theme: String, CaseIterable {
    case auto = "auto"
    case light = "light"
    case dark = "dark"
    case tnblue = "tnblue"

    var title: String {
        switch self {
        case .auto: return "System (Auto)"
        case .light: return "GitHub Light"
        case .dark: return "GitHub Dark"
        case .tnblue: return "Tomorrow Night Blue"
        }
    }

    static var current: Theme {
        get {
            guard let raw = UserDefaults.standard.string(forKey: "theme"),
                  let t = Theme(rawValue: raw) else { return .dark }
            return t
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "theme")
        }
    }
}

// MARK: - Web view

/// Adds "Comment on Selection…" to the right-click menu, and forwards trackpad pinches to the page
/// so they zoom the Mermaid diagram under the fingers (see Mermaid.swift) instead of nothing.
final class CommentableWebView: WKWebView {
    override func magnify(with event: NSEvent) {
        let (x, y) = pagePoint(event)
        let phase = switch event.phase {
            case .began: "begin"
            case .ended, .cancelled: "end"
            default: "change"
        }
        evaluateJavaScript("window.mdvZoom?.pinch(\(x), \(y), \(event.magnification), '\(phase)')")
    }

    /// Two-finger double tap.
    override func smartMagnify(with event: NSEvent) {
        let (x, y) = pagePoint(event)
        evaluateJavaScript("window.mdvZoom?.toggle(\(x), \(y))")
    }

    /// Event location in CSS pixels from the top-left of the viewport.
    private func pagePoint(_ event: NSEvent) -> (Double, Double) {
        let p = convert(event.locationInWindow, from: nil)
        return (Double(p.x), Double(isFlipped ? p.y : bounds.height - p.y))
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        let item = NSMenuItem(title: "Comment on Selection…",
                              action: #selector(DocumentWindowController.commentOnSelection(_:)),
                              keyEquivalent: "")
        item.target = window?.windowController
        item.representedObject = "mouse"
        menu.insertItem(item, at: 0)
        menu.insertItem(.separator(), at: 1)
    }
}

/// Forwards script messages without the user content controller retaining the window controller.
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

// MARK: - Document window

struct Comment {
    let start: Int
    let end: Int
    let selector: String
    let text: String
    let note: String
    let file: String
}

final class DocumentWindowController: NSWindowController, NSWindowDelegate, WKNavigationDelegate,
                                      WKScriptMessageHandler, NSMenuItemValidation {
    private(set) var fileURL: URL
    private let rootDirectoryURL: URL
    private var backStack: [URL] = []
    private var pendingFragment: String?
    var onClose: ((DocumentWindowController) -> Void)?

    private var isHTML: Bool {
        htmlExtensions.contains(fileURL.pathExtension.lowercased())
    }

    private let webView: WKWebView
    private let pageURL: URL
    private var watcher: DispatchSourceFileSystemObject?
    private var pageLoaded = false
    private var closed = false
    /// The file as the page shows it (nil if unreadable).
    private var shownData: Data?
    /// Goes up when the file changes under the page, not when a checkbox is clicked, so that
    /// quick successive clicks stay valid while clicks on an outdated page are refused.
    private var revision = 0

    private var comments: [Comment] = []
    /// Free text for the prompt that isn't tied to a selection.
    private var generalNote = ""
    /// What Copy Prompt / Clear removed; ⌘Z brings it back until a new comment or note is started.
    private var undoBuffer: (comments: [Comment], note: String)?

    private var hasPromptContent: Bool {
        !comments.isEmpty || !generalNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    init(fileURL: URL) {
        self.fileURL = fileURL
        self.rootDirectoryURL = fileURL.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
        pageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mdviewer-\(UUID().uuidString).html")
        let config = WKWebViewConfiguration()
        webView = CommentableWebView(frame: .zero, configuration: config)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 900),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.contentView = webView
        window.minSize = NSSize(width: 320, height: 240)
        super.init(window: window)

        window.delegate = self
        webView.navigationDelegate = self
        let ucc = webView.configuration.userContentController
        ucc.add(WeakScriptMessageHandler(self), name: "mdv")
        let scriptSource = "window.__mdvCommentStyles = \(jsString(commentStyles));\n\(commentScript)"
        ucc.addUserScript(WKUserScript(source: scriptSource, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        updateWindowTitle()
        loadPage()
        watch()
    }

    private func updateWindowTitle() {
        let directory = (fileURL.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        window?.title = "\(fileURL.lastPathComponent) — \(directory)"
        window?.representedURL = fileURL
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    // MARK: Rendering

    private func renderedBody() -> String {
        do {
            let data = try Data(contentsOf: fileURL)
            if data != shownData { revision += 1 }
            shownData = data
            let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            return MarkdownRenderer.html(from: text)
        } catch {
            shownData = nil
            return "<p class=\"error\">Could not read \(fileURL.path): \(error.localizedDescription)</p>"
        }
    }

    private func loadPage() {
        if isHTML {
            shownData = try? Data(contentsOf: fileURL)
            revision += 1
            webView.loadFileURL(fileURL, allowingReadAccessTo: URL(fileURLWithPath: "/"))
            return
        }
        let base = fileURL.deletingLastPathComponent().absoluteString
        let body = renderedBody() // updates `revision`
        let themeAttr = Theme.current == .auto ? "" : " data-theme=\"\(Theme.current.rawValue)\""
        let html = """
        <!doctype html>
        <html\(themeAttr)><head><meta charset="utf-8">
        <base href="\(base)">
        <style>\(stylesheet)\(commentStyles)\(mermaidStyles)</style>
        </head><body><article id="content" data-revision="\(revision)">\(body)</article>
        <script>\(commentScript)</script>
        <script>\(taskScript)</script>
        \(mermaidScripts)</body></html>
        """
        try? html.write(to: pageURL, atomically: true, encoding: .utf8)
        webView.loadFileURL(pageURL, allowingReadAccessTo: URL(fileURLWithPath: "/"))
    }

    func applyTheme(_ theme: Theme) {
        guard !isHTML else { return }
        if theme == .auto {
            webView.evaluateJavaScript("delete document.documentElement.dataset.theme; window.mdvMermaid?.render();")
        } else {
            webView.evaluateJavaScript("document.documentElement.dataset.theme = \(jsString(theme.rawValue)); window.mdvMermaid?.render();")
        }
    }

    /// Swaps the content in place so the scroll position is kept.
    @objc func reloadDocument(_ sender: Any?) {
        if isHTML {
            shownData = try? Data(contentsOf: fileURL)
            revision += 1
            webView.reload()
            return
        }
        guard pageLoaded else { return loadPage() }
        let body = renderedBody() // updates `revision`
        webView.evaluateJavaScript("""
            document.getElementById('content').innerHTML = \(jsString(body));
            document.getElementById('content').dataset.revision = \(revision);
            window.mdvMermaid?.render();
            """)
        pushComments()
    }

    /// For the file watcher: our own checkbox writes are already on screen, and redrawing
    /// for them would swallow a click that is in progress.
    private func reloadIfChanged() {
        if (try? Data(contentsOf: fileURL)) != shownData { reloadDocument(nil) }
    }

    // MARK: Tasks

    private func setTask(line: Int, checked: Bool, revision pageRevision: Int) {
        do {
            guard pageRevision == revision, let shownData else { throw TaskToggleError.fileChanged }
            self.shownData = try TaskList.set(checked: checked, line: line, in: fileURL, expected: shownData)
        } catch {
            reloadDocument(nil) // puts the checkbox back to what the file says
            let message = "Checkbox not saved: \(error.localizedDescription)"
            webView.evaluateJavaScript("mdv.toast(\(jsString(message)))")
        }
    }

    // MARK: Comments

    @objc func commentOnSelection(_ sender: Any?) {
        let fromMouse = (sender as? NSMenuItem)?.representedObject as? String == "mouse"
        webView.evaluateJavaScript("mdv.begin(\(fromMouse))")
    }

    @objc func editGeneralNote(_ sender: Any?) {
        webView.evaluateJavaScript("mdv.focusNote()")
    }

    @objc func copyPrompt(_ sender: Any?) {
        guard hasPromptContent else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(promptText(), forType: .string)
        stashForUndo()
        pushComments()
        webView.evaluateJavaScript("mdv.toast('Prompt copied, paste it in your terminal  ·  ⌘Z restores the comments')")
    }

    @objc func restoreComments(_ sender: Any?) {
        guard let buffer = undoBuffer else { return }
        comments = buffer.comments + comments
        generalNote = [buffer.note, generalNote].filter { !$0.isEmpty }.joined(separator: "\n\n")
        undoBuffer = nil
        pushComments()
    }

    private func stashForUndo() {
        undoBuffer = (comments, generalNote)
        comments = []
        generalNote = ""
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(restoreComments(_:)): return undoBuffer != nil
        case #selector(copyPrompt(_:)): return hasPromptContent
        case #selector(goBack(_:)): return !backStack.isEmpty
        default: return true
        }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "task":
            guard let line = body["line"] as? Int, let checked = body["checked"] as? Bool,
                  let pageRevision = body["revision"] as? Int else { return }
            setTask(line: line, checked: checked, revision: pageRevision)
            return
        case "copyText":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(body["text"] as? String ?? "", forType: .string)
            return
        case "add":
            guard let text = body["text"] as? String, let note = body["note"] as? String else { return }
            guard (body["file"] as? String) == fileURL.path else {
                let name = ((body["file"] as? String) as NSString?)?.lastPathComponent ?? "another file"
                webView.evaluateJavaScript("mdv.toast(\(jsString("Wrong file: this comment was for \(name), but \(fileURL.lastPathComponent) is open. Not added.")), true)")
                return
            }
            let selector = (body["selector"] as? String) ?? ""
            if !selector.isEmpty {
                comments.append(Comment(start: 0, end: 0, selector: selector, text: text, note: note, file: fileURL.path))
            } else {
                guard let start = body["start"] as? Int, let end = body["end"] as? Int else { return }
                let lines = narrowedLines(start: start, end: end, selection: text)
                comments.append(Comment(start: lines.lowerBound, end: lines.upperBound, selector: "", text: text, note: note, file: fileURL.path))
            }
            undoBuffer = nil
        case "delete":
            guard let index = body["index"] as? Int, comments.indices.contains(index) else { return }
            comments.remove(at: index)
        case "note":
            // The page already shows what was typed, so no push back (it would fight the cursor).
            generalNote = body["text"] as? String ?? ""
            if !generalNote.isEmpty { undoBuffer = nil }
            return
        case "clear":
            stashForUndo()
        case "openFile":
            if let path = body["file"] as? String, path != fileURL.path {
                navigateInWindow(to: URL(fileURLWithPath: path), fragment: nil)
            }
            return
        case "copy":
            return copyPrompt(nil)
        case "back":
            return goBack(nil)
        default:
            return
        }
        pushComments()
    }

    private func pushComments() {
        let list = comments.map {
            ["start": $0.start, "end": $0.end, "selector": $0.selector, "text": $0.text, "note": $0.note, "file": $0.file] as [String: Any]
        }
        let json = String(decoding: try! JSONSerialization.data(withJSONObject: list), as: UTF8.self)
        webView.evaluateJavaScript("mdv.setComments(\(json), \(jsString(generalNote)), \(jsString(fileURL.path))); mdv.setBackVisible(\(!backStack.isEmpty));")
    }

    private func promptText() -> String {
        var out = "Comments:\n"
        var n = 0
        var files: [String] = []
        for c in comments where !files.contains(c.file) { files.append(c.file) }
        for file in files {
            out += "\nIn \((file as NSString).abbreviatingWithTildeInPath):\n"
            for c in comments where c.file == file {
                n += 1
                let loc: String
                if !c.selector.isEmpty {
                    loc = "`\(c.selector)`"
                } else {
                    loc = c.start == c.end ? "Line \(c.start)" : "Lines \(c.start)-\(c.end)"
                }
                let note = c.note.components(separatedBy: "\n").map { "   " + $0 }.joined(separator: "\n")
                out += "\n\(n). \(loc) (\"\(excerpt(c.text))\"):\n\(note)\n"
            }
        }
        let note = generalNote.trimmingCharacters(in: .whitespacesAndNewlines)
        if !note.isEmpty { out += "\n\(note)\n" }
        return out
    }

    private func excerpt(_ text: String) -> String {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard flat.count > 120 else { return flat }
        return "\(flat.prefix(57)) … \(flat.suffix(57))"
    }

    /// A rendered block (e.g. a paragraph) can span several source lines; find the lines where the
    /// selection actually starts and ends by matching its text against the de-Markdowned source.
    private func narrowedLines(start: Int, end: Int, selection: String) -> ClosedRange<Int> {
        let fallback = start...max(start, end)
        guard start < end,
              let source = try? String(contentsOf: fileURL, encoding: .utf8) else { return fallback }
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard end <= lines.count else { return fallback }

        // Join the block's lines into one searchable string, remembering where each line begins.
        var joined = ""
        var offsets: [(line: Int, offset: Int)] = []
        for no in start...end {
            let plain = plainText(lines[no - 1])
            guard !plain.isEmpty else { continue }
            if !joined.isEmpty { joined += " " }
            offsets.append((no, joined.count))
            joined += plain
        }
        let wanted = plainText(selection)
        guard !wanted.isEmpty, !offsets.isEmpty else { return fallback }
        let lineAt = { (offset: Int) in offsets.last(where: { $0.offset <= offset })?.line ?? start }

        var first = start
        if let r = joined.range(of: String(wanted.prefix(40))) {
            first = lineAt(joined.distance(from: joined.startIndex, to: r.lowerBound))
        }
        var last = end
        let tail = String(wanted.suffix(40))
        if let r = joined.range(of: tail, options: .backwards) {
            last = lineAt(joined.distance(from: joined.startIndex, to: r.upperBound) - 1)
        }
        return first <= last ? first...last : fallback
    }

    /// Roughly what a line looks like once rendered: no Markdown markers, collapsed whitespace.
    private func plainText(_ s: String) -> String {
        s.replacingOccurrences(of: #"^\s*(>\s*)*([-*+]|\d+[.)])\s+(\[[ xX]\]\s+)?"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"[*_`~#>\\|]"#, with: "", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .lowercased()
    }

    // MARK: File watching

    private func watch() {
        watcher?.cancel()
        watcher = nil
        guard !closed else { return }

        let fd = Darwin.open(fileURL.path, O_EVTONLY)
        guard fd >= 0 else {
            // File may be mid-save (atomic replace); try again shortly.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.watch() }
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self, let events = self.watcher?.data else { return }
            if events.contains(.delete) || events.contains(.rename) {
                // Editors often save by replacing the file: re-attach to the new one.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    self.watch()
                    self.reloadIfChanged()
                }
            } else {
                self.reloadIfChanged()
            }
        }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        watcher = source
    }

    // MARK: Find

    @objc func showFindBar(_ sender: Any?) {
        webView.evaluateJavaScript("mdv.findOpen()")
    }

    @objc func findNext(_ sender: Any?) {
        webView.evaluateJavaScript("mdv.findNext()")
    }

    @objc func findPrevious(_ sender: Any?) {
        webView.evaluateJavaScript("mdv.findPrev()")
    }

    // MARK: Zoom

    @objc func zoomIn(_ sender: Any?) { webView.pageZoom = min(webView.pageZoom + 0.1, 3) }
    @objc func zoomOut(_ sender: Any?) { webView.pageZoom = max(webView.pageZoom - 0.1, 0.5) }
    @objc func actualSize(_ sender: Any?) { webView.pageZoom = 1 }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        closed = true
        watcher?.cancel()
        watcher = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "mdv")
        try? FileManager.default.removeItem(at: pageURL)
        onClose?(self)
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pageLoaded = true
        pushComments()
        if let fragment = pendingFragment {
            pendingFragment = nil
            webView.evaluateJavaScript(
                "document.getElementById(\(jsString(fragment)))?.scrollIntoView({behavior: 'smooth'})")
        }
    }

    @objc func goBack(_ sender: Any?) {
        guard let prev = backStack.popLast() else { return }
        switchToFile(prev, fragment: nil)
    }

    private func navigateInWindow(to target: URL, fragment: String?) {
        backStack.append(fileURL)
        switchToFile(target, fragment: fragment)
    }

    private func switchToFile(_ target: URL, fragment: String?) {
        fileURL = target
        pendingFragment = fragment
        pageLoaded = false
        shownData = nil
        updateWindowTitle()
        loadPage()
        watch()
    }

    private func isInsideRootDirectory(_ url: URL) -> Bool {
        let targetDir = url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path
        let rootPath = rootDirectoryURL.path
        return targetDir == rootPath || targetDir.hasPrefix(rootPath + "/")
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else {
            return decisionHandler(.cancel)
        }

        // Never allow remote navigation inside the viewer window; open clicked remote links externally.
        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" || scheme == "mailto" {
            decisionHandler(.cancel)
            if action.navigationType == .linkActivated || action.targetFrame?.isMainFrame == true {
                NSWorkspace.shared.open(url)
            }
            return
        }

        guard action.navigationType == .linkActivated else {
            return decisionHandler(.allow)
        }
        decisionHandler(.cancel)

        let docDir = fileURL.deletingLastPathComponent().path
        if url.isFileURL, let fragment = url.fragment,
           [docDir, fileURL.path, pageURL.path].contains(url.path) {
            let id = fragment.removingPercentEncoding ?? fragment
            webView.evaluateJavaScript(
                "document.getElementById(\(jsString(id)))?.scrollIntoView({behavior: 'smooth'})")
            return
        }

        if url.isFileURL {
            var cleanComponents = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let fragment = cleanComponents?.percentEncodedFragment?.removingPercentEncoding ?? url.fragment
            cleanComponents?.fragment = nil
            cleanComponents?.query = nil
            var targetURL = (cleanComponents?.url ?? url).standardizedFileURL.resolvingSymlinksInPath()

            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: targetURL.path, isDirectory: &isDir), isDir.boolValue {
                for indexName in ["index.html", "index.htm", "README.md", "index.md"] {
                    let candidate = targetURL.appendingPathComponent(indexName)
                    if FileManager.default.fileExists(atPath: candidate.path) {
                        targetURL = candidate.standardizedFileURL.resolvingSymlinksInPath()
                        break
                    }
                }
            }

            if supportedExtensions.contains(targetURL.pathExtension.lowercased()),
               FileManager.default.fileExists(atPath: targetURL.path),
               isInsideRootDirectory(targetURL) {
                if targetURL == fileURL {
                    if let fragment {
                        webView.evaluateJavaScript(
                            "document.getElementById(\(jsString(fragment)))?.scrollIntoView({behavior: 'smooth'})")
                    }
                } else {
                    navigateInWindow(to: targetURL, fragment: fragment)
                }
                return
            }
        }

        NSWorkspace.shared.open(url)
    }
}

private func jsString(_ s: String) -> String {
    let data = try! JSONSerialization.data(withJSONObject: s, options: .fragmentsAllowed)
    return String(decoding: data, as: UTF8.self)
}

// MARK: - App delegate

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var controllers: [DocumentWindowController] = []
    private var cascadePoint = NSPoint.zero

    func application(_ application: NSApplication, open urls: [URL]) {
        urls.forEach(openFile)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Support running the binary directly: MDViewer [--theme tnblue] file.md
        let args = Array(CommandLine.arguments.dropFirst())
        var i = 0
        while i < args.count {
            let arg = args[i]
            if (arg == "--theme" || arg == "-t"), i + 1 < args.count {
                if let t = Theme(rawValue: args[i + 1].lowercased()) { Theme.current = t }
                i += 2
                continue
            } else if arg.hasPrefix("--theme=") {
                let val = String(arg.dropFirst("--theme=".count)).lowercased()
                if let t = Theme(rawValue: val) { Theme.current = t }
                i += 1
                continue
            } else if !arg.hasPrefix("-") {
                openFile(URL(fileURLWithPath: arg))
            }
            i += 1
        }
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async {
            if self.controllers.isEmpty { self.openDocument(nil) }
        }
    }

    @objc func selectTheme(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let theme = Theme(rawValue: raw) else { return }
        Theme.current = theme
        controllers.forEach { $0.applyTheme(theme) }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(selectTheme(_:)) {
            item.state = (item.representedObject as? String) == Theme.current.rawValue ? .on : .off
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func openFile(_ url: URL) {
        let url = url.standardizedFileURL.resolvingSymlinksInPath()
        if let existing = controllers.first(where: { $0.fileURL == url }) {
            existing.showWindow(nil)
            return
        }
        let controller = DocumentWindowController(fileURL: url)
        controller.onClose = { [weak self] closed in
            self?.controllers.removeAll { $0 === closed }
        }
        if let window = controller.window {
            if controllers.isEmpty { window.center() }
            cascadePoint = window.cascadeTopLeft(
                from: cascadePoint == .zero ? NSPoint(x: window.frame.minX, y: window.frame.maxY) : cascadePoint)
        }
        controllers.append(controller)
        controller.showWindow(nil)
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
    }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = supportedExtensions.compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK {
            panel.urls.forEach(openFile)
        } else if controllers.isEmpty {
            NSApp.terminate(nil)
        }
    }
}

// MARK: - Menu

func buildMainMenu() -> NSMenu {
    let main = NSMenu()

    func submenu(_ title: String, _ items: [NSMenuItem]) {
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        let holder = NSMenuItem()
        holder.submenu = menu
        main.addItem(holder)
    }

    func item(_ title: String, _ action: Selector?, _ key: String = "",
              _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    submenu("MDViewer", [
        item("About MDViewer", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
        .separator(),
        item("Hide MDViewer", #selector(NSApplication.hide(_:)), "h"),
        item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
        item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
        .separator(),
        item("Quit MDViewer", #selector(NSApplication.terminate(_:)), "q"),
    ])
    submenu("File", [
        item("Open…", #selector(AppDelegate.openDocument(_:)), "o"),
        item("Reload", #selector(DocumentWindowController.reloadDocument(_:)), "r"),
        .separator(),
        item("Close", #selector(NSWindow.performClose(_:)), "w"),
    ])
    submenu("Edit", [
        item("Restore Comments", #selector(DocumentWindowController.restoreComments(_:)), "z"),
        .separator(),
        item("Cut", #selector(NSText.cut(_:)), "x"),
        item("Copy", #selector(NSText.copy(_:)), "c"),
        item("Paste", #selector(NSText.paste(_:)), "v"),
        item("Select All", #selector(NSText.selectAll(_:)), "a"),
        .separator(),
        item("Find…", #selector(DocumentWindowController.showFindBar(_:)), "f"),
        item("Find Next", #selector(DocumentWindowController.findNext(_:)), "g"),
        item("Find Previous", #selector(DocumentWindowController.findPrevious(_:)), "g", [.command, .shift]),
        .separator(),
        item("Comment on Selection…", #selector(DocumentWindowController.commentOnSelection(_:)), "e"),
        item("General Note…", #selector(DocumentWindowController.editGeneralNote(_:)), "e", [.command, .shift]),
        item("Copy Prompt", #selector(DocumentWindowController.copyPrompt(_:)), "c", [.command, .shift]),
    ])
    let themeMenu = NSMenu(title: "Theme")
    for t in Theme.allCases {
        let mi = NSMenuItem(title: t.title, action: #selector(AppDelegate.selectTheme(_:)), keyEquivalent: "")
        mi.representedObject = t.rawValue
        themeMenu.addItem(mi)
    }
    let themeHolder = NSMenuItem(title: "Theme", action: nil, keyEquivalent: "")
    themeHolder.submenu = themeMenu

    submenu("View", [
        item("Back", #selector(DocumentWindowController.goBack(_:)), "["),
        .separator(),
        themeHolder,
        .separator(),
        item("Actual Size", #selector(DocumentWindowController.actualSize(_:)), "0"),
        item("Zoom In", #selector(DocumentWindowController.zoomIn(_:)), "="),
        item("Zoom In", #selector(DocumentWindowController.zoomIn(_:)), "+"),
        item("Zoom Out", #selector(DocumentWindowController.zoomOut(_:)), "-"),
        .separator(),
        item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
    ])
    submenu("Window", [
        item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
    ])
    main.items.last?.submenu.map { NSApp.windowsMenu = $0 }
    return main
}

// MARK: - Styles

let stylesheet = """
:root, :root[data-theme="light"] {
  color-scheme: light; --fg: #1f2328; --muted: #59636e; --bg: #ffffff;
  --border: #d1d9e0; --code-bg: #f6f8fa; --link: #0969da;
  --heading: var(--fg); --code-fg: var(--fg); --quote-border: var(--border);
}
@media (prefers-color-scheme: dark) {
  :root:not([data-theme="light"]) {
    color-scheme: dark; --fg: #e6edf3; --muted: #9198a1; --bg: #0d1117;
    --border: #3d444d; --code-bg: #151b23; --link: #4493f8;
    --heading: var(--fg); --code-fg: var(--fg); --quote-border: var(--border);
  }
}
:root[data-theme="dark"] {
  color-scheme: dark; --fg: #e6edf3; --muted: #9198a1; --bg: #0d1117;
  --border: #3d444d; --code-bg: #151b23; --link: #4493f8;
  --heading: var(--fg); --code-fg: var(--fg); --quote-border: var(--border);
}
:root[data-theme="tnblue"] {
  color-scheme: dark;
  --fg: #ffffff;
  --muted: #7285b7;
  --bg: #002451;
  --border: #003f8e;
  --code-bg: #001733;
  --link: #bbdaff;
  --heading: #ffeead;
  --code-fg: #d1f1a9;
  --quote-border: #003f8e;
  --mdv-accent: #ff9da4;
  --mdv-tint: rgba(255, 157, 164, .18);
}
:root[data-theme="tnblue"] ::selection { background: #003f8e; }
html { background: var(--bg); }
body { margin: 0; padding: 32px 40px 64px; color: var(--fg); background: var(--bg);
       font: 16px/1.6 -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif;
       -webkit-font-smoothing: antialiased; }
article { max-width: 820px; margin: 0 auto; word-wrap: break-word; }
h1, h2, h3, h4, h5, h6 { margin: 1.5em 0 0.6em; line-height: 1.25; font-weight: 600; color: var(--heading, var(--fg)); }
h1 { font-size: 2em; padding-bottom: .3em; border-bottom: 1px solid var(--border); }
h2 { font-size: 1.5em; padding-bottom: .3em; border-bottom: 1px solid var(--border); }
h3 { font-size: 1.25em; } h4 { font-size: 1em; } h5 { font-size: .875em; }
h6 { font-size: .85em; color: var(--muted); }
article > :first-child { margin-top: 0; }
p, ul, ol, blockquote, pre { margin: 0 0 1em; }
a { color: var(--link); text-decoration: none; } a:hover { text-decoration: underline; }
code, pre { font: 0.875em/1.45 ui-monospace, "SF Mono", Menlo, monospace; }
code { background: var(--code-bg); color: var(--code-fg, var(--fg)); padding: .2em .4em; border-radius: 6px; }
pre { background: var(--code-bg); color: var(--fg); padding: 16px; border-radius: 6px; overflow: auto; border: 1px solid var(--border); }
pre code { background: none; color: inherit; padding: 0; font-size: 1em; }
blockquote { margin-left: 0; padding: 0 1em; color: var(--muted); border-left: .25em solid var(--quote-border, var(--border)); }
ul, ol { padding-left: 2em; } li + li { margin: .25em 0 0; }
li > ul, li > ol { margin: .25em 0 0; }
li.task { list-style: none; } li.task input { margin: 0 .3em 0 -1.4em; vertical-align: middle; }
li.task input[data-task] { cursor: pointer; }
hr { height: 2px; border: 0; background: var(--border); margin: 24px 0; }
img { max-width: 100%; }
table { display: block; width: max-content; max-width: 100%; overflow: auto; margin: 0 0 1em;
        border-collapse: collapse; }
th, td { padding: 6px 13px; border: 1px solid var(--border); }
th { font-weight: 600; color: var(--heading, var(--fg)); }
tbody tr:nth-child(2n) { background: var(--code-bg); }
.error { color: #ff9da4; }
"""

// MARK: - Entry point

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.mainMenu = buildMainMenu()
app.run()

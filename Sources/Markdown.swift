import Foundation

/// Minimal Markdown → HTML renderer.
/// Supports: headings (ATX + setext), paragraphs, emphasis, strikethrough, inline code,
/// fenced code blocks (```mermaid → diagram), blockquotes, nested ordered/unordered lists, task lists, tables,
/// horizontal rules, links, autolinks and images. Raw HTML is escaped.
final class MarkdownRenderer {
    private var slugCounts: [String: Int] = [:]
    private var placeholders: [String] = []
    private var taskLines: Set<Int> = []

    static func html(from text: String) -> String {
        MarkdownRenderer().render(text)
    }

    func render(_ text: String) -> String {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\t", with: "    ")
        let lines = normalized.components(separatedBy: "\n")
        return renderBlocks(lines, Array(1...lines.count))
    }

    // MARK: - Blocks

    /// Source line range attribute, used by the viewer to map selections back to the file.
    private func src(_ first: Int, _ last: Int) -> String {
        " data-src=\"\(first)-\(last)\""
    }

    /// `nos[i]` is the 1-based source line number of `lines[i]`.
    private func renderBlocks(_ lines: [String], _ nos: [Int], tight: Bool = false) -> String {
        var out = ""
        var paragraph: [String] = []
        var paragraphNos: [Int] = []
        var i = 0

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            let body = inline(paragraph.joined(separator: "\n"))
            out += tight ? body + "\n" : "<p\(src(paragraphNos.first!, paragraphNos.last!))>\(body)</p>\n"
            paragraph.removeAll()
            paragraphNos.removeAll()
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                flushParagraph()
                i += 1
                continue
            }

            // Fenced code block
            if let fence = fenceMarker(trimmed) {
                flushParagraph()
                let lang = trimmed.dropFirst(fence.count).trimmingCharacters(in: .whitespaces)
                    .split(separator: " ").first.map(String.init) ?? ""
                var code: [String] = []
                let firstNo = nos[i]
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    code.append(lines[i])
                    i += 1
                }
                let lastNo = nos[min(i, lines.count - 1)]
                i += 1
                if lang.lowercased() == "mermaid" {
                    // Drawn in the page by Mermaid.swift; the escaped source is the fallback.
                    out += "<pre class=\"mermaid\"\(src(firstNo, lastNo))>\(escape(code.joined(separator: "\n")))</pre>\n"
                    continue
                }
                let cls = lang.isEmpty ? "" : " class=\"language-\(escape(lang))\""
                out += "<pre\(src(firstNo, lastNo))><code\(cls)>\(escape(code.joined(separator: "\n")))</code></pre>\n"
                continue
            }

            // Setext headings
            if !paragraph.isEmpty, let level = setextLevel(trimmed) {
                let text = paragraph.joined(separator: " ")
                let firstNo = paragraphNos.first!
                paragraph.removeAll()
                paragraphNos.removeAll()
                out += heading(level: level, text: text, lines: (firstNo, nos[i]))
                i += 1
                continue
            }

            // ATX headings
            if match(#"^#{1,6}(\s+|$)"#, trimmed) != nil {
                flushParagraph()
                let level = trimmed.prefix(while: { $0 == "#" }).count
                var text = String(trimmed.dropFirst(level)).trimmingCharacters(in: .whitespaces)
                text = text.replacingOccurrences(of: #"\s+#+\s*$"#, with: "", options: .regularExpression)
                if text.allSatisfy({ $0 == "#" }) { text = "" }
                out += heading(level: level, text: text, lines: (nos[i], nos[i]))
                i += 1
                continue
            }

            // Horizontal rule
            if match(#"^([-*_])(\s*\1){2,}$"#, trimmed) != nil {
                flushParagraph()
                out += "<hr\(src(nos[i], nos[i]))>\n"
                i += 1
                continue
            }

            // Blockquote
            if trimmed.hasPrefix(">") {
                flushParagraph()
                var quoted: [String] = []
                var quotedNos: [Int] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix(">") {
                        var rest = t.dropFirst()
                        if rest.hasPrefix(" ") { rest = rest.dropFirst() }
                        quoted.append(String(rest))
                    } else if !t.isEmpty, !(quoted.last?.isEmpty ?? true) {
                        quoted.append(t) // lazy continuation
                    } else {
                        break
                    }
                    quotedNos.append(nos[i])
                    i += 1
                }
                let attr = src(quotedNos.first!, quotedNos.last!)
                out += "<blockquote\(attr)>\n\(renderBlocks(quoted, quotedNos))</blockquote>\n"
                continue
            }

            // Lists
            if let item = listItem(line) {
                flushParagraph()
                let (html, next) = renderList(lines, nos, from: i, first: item)
                out += html
                i = next
                continue
            }

            // Tables (GitHub style): header row, delimiter row, body rows
            if i + 1 < lines.count, let (html, next) = renderTable(lines, nos, from: i) {
                flushParagraph()
                out += html
                i = next
                continue
            }

            paragraph.append(line)
            paragraphNos.append(nos[i])
            i += 1
        }
        flushParagraph()
        return out
    }

    private struct ListItem {
        let indent: Int
        let ordered: Bool
        let number: Int
        let contentIndent: Int
        let content: String
    }

    private func listItem(_ line: String) -> ListItem? {
        guard let r = line.range(of: #"^ *([-*+]|\d{1,9}[.)])( +|$)"#, options: .regularExpression) else { return nil }
        let prefix = String(line[r])
        let indent = prefix.prefix(while: { $0 == " " }).count
        let marker = prefix.trimmingCharacters(in: .whitespaces)
        let ordered = marker.first!.isNumber
        let number = ordered ? Int(marker.dropLast()) ?? 1 : 1
        // Large gaps after the marker are treated as one space (content starts there).
        let contentIndent = min(prefix.count, indent + marker.count + 1)
        return ListItem(indent: indent, ordered: ordered, number: number,
                        contentIndent: contentIndent,
                        content: String(line[r.upperBound...]))
    }

    private func renderList(_ lines: [String], _ nos: [Int], from start: Int,
                            first: ListItem) -> (String, Int) {
        var items: [[String]] = [[first.content]]
        var itemNos: [[Int]] = [[nos[start]]]
        var contentIndent = first.contentIndent
        var i = start + 1

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let indent = line.prefix(while: { $0 == " " }).count

            if trimmed.isEmpty {
                items[items.count - 1].append("")
                itemNos[itemNos.count - 1].append(nos[i])
                i += 1
                continue
            }
            let afterBlank = items.last?.last == ""

            if indent >= contentIndent {
                items[items.count - 1].append(String(line.dropFirst(contentIndent)))
                itemNos[itemNos.count - 1].append(nos[i])
            } else if let item = listItem(line) {
                guard item.ordered == first.ordered, indent < contentIndent else { break }
                items.append([item.content])
                itemNos.append([nos[i]])
                contentIndent = item.contentIndent
            } else if !afterBlank {
                items[items.count - 1].append(trimmed) // lazy continuation
                itemNos[itemNos.count - 1].append(nos[i])
            } else {
                break
            }
            i += 1
        }

        // Drop trailing blank lines; a list is "loose" if blank lines separate its content.
        var loose = false
        for idx in items.indices {
            var hadTrailingBlank = false
            while items[idx].count > 1, items[idx].last == "" {
                items[idx].removeLast()
                itemNos[idx].removeLast()
                hadTrailingBlank = true
            }
            if (items[idx].count > 1 && items[idx].contains("")) || (hadTrailingBlank && idx < items.count - 1) {
                loose = true
            }
        }
        // Give back trailing blank lines consumed after the list.
        while i > start + 1, lines[i - 1].trimmingCharacters(in: .whitespaces).isEmpty { i -= 1 }

        let tag = first.ordered ? "ol" : "ul"
        let startAttr = first.ordered && first.number != 1 ? " start=\"\(first.number)\"" : ""
        var out = "<\(tag)\(startAttr)\(src(itemNos.first!.first!, itemNos.last!.last!))>\n"
        for (var item, lineNos) in zip(items, itemNos) {
            var checkbox = ""
            if let firstLine = item.first,
               let r = firstLine.range(of: #"^\[( |x|X)\]( +|$)"#, options: .regularExpression) {
                let checked = firstLine[r].lowercased().contains("x")
                // `- [ ] - [ ] x` has two boxes on one line: only the first one can be toggled.
                let line = lineNos[0]
                let target = taskLines.insert(line).inserted ? "data-task=\"\(line)\"" : "disabled"
                checkbox = "<input type=\"checkbox\" \(target)\(checked ? " checked" : "")> "
                item[0] = String(firstLine[r.upperBound...])
            }
            let cls = checkbox.isEmpty ? "" : " class=\"task\""
            let attr = src(lineNos.first!, lineNos.last!)
            out += "<li\(cls)\(attr)>\(checkbox)\(renderBlocks(item, lineNos, tight: !loose))</li>\n"
        }
        out += "</\(tag)>\n"
        return (out, i)
    }

    private func renderTable(_ lines: [String], _ nos: [Int], from start: Int) -> (String, Int)? {
        guard lines[start].contains("|"),
              match(#"^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$"#, lines[start + 1]) != nil else { return nil }
        let headers = tableCells(lines[start])
        let aligns = tableCells(lines[start + 1]).map { spec -> String in
            switch (spec.hasPrefix(":"), spec.hasSuffix(":")) {
            case (true, true): return " style=\"text-align: center\""
            case (false, true): return " style=\"text-align: right\""
            case (true, false): return " style=\"text-align: left\""
            default: return ""
            }
        }
        guard headers.count == aligns.count else { return nil }

        // Rows are padded or truncated to the header's column count.
        func row(_ cells: [String], tag: String, line: Int) -> String {
            let html = aligns.indices.map { c in
                "<\(tag)\(aligns[c])>\(c < cells.count ? inline(cells[c]) : "")</\(tag)>"
            }.joined()
            return "<tr\(src(line, line))>\(html)</tr>\n"
        }

        var body = ""
        var i = start + 2
        while i < lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, trimmed.contains("|") else { break }
            body += row(tableCells(lines[i]), tag: "td", line: nos[i])
            i += 1
        }

        var out = "<table\(src(nos[start], nos[i - 1]))>\n<thead>\n"
        out += row(headers, tag: "th", line: nos[start]) + "</thead>\n"
        if !body.isEmpty { out += "<tbody>\n\(body)</tbody>\n" }
        return (out + "</table>\n", i)
    }

    /// Splits a table row on unescaped pipes; outer pipes are optional.
    private func tableCells(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|"), !s.hasSuffix("\\|") { s.removeLast() }

        var cells: [String] = []
        var current = ""
        var escaped = false
        for ch in s {
            if ch == "|", !escaped {
                cells.append(current)
                current = ""
            } else {
                current.append(ch)
            }
            escaped = ch == "\\" && !escaped
        }
        cells.append(current)
        return cells.map {
            $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\|", with: "|")
        }
    }

    private func fenceMarker(_ trimmed: String) -> String? {
        for ch: Character in ["`", "~"] {
            let run = trimmed.prefix(while: { $0 == ch })
            if run.count >= 3 { return String(run) }
        }
        return nil
    }

    private func setextLevel(_ trimmed: String) -> Int? {
        if match(#"^=+$"#, trimmed) != nil { return 1 }
        if match(#"^-+$"#, trimmed) != nil { return 2 }
        return nil
    }

    private func heading(level: Int, text: String, lines: (Int, Int)) -> String {
        var slug = text.lowercased()
            .replacingOccurrences(of: #"[^\p{L}\p{N}\s-]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: #"\s+"#, with: "-", options: .regularExpression)
        let count = slugCounts[slug, default: 0]
        slugCounts[slug] = count + 1
        if count > 0 { slug += "-\(count)" }
        return "<h\(level) id=\"\(escape(slug))\"\(src(lines.0, lines.1))>\(inline(text))</h\(level)>\n"
    }

    // MARK: - Inline

    private func inline(_ source: String) -> String {
        var s = source

        // Hard line breaks: two trailing spaces or a trailing backslash.
        s = replace(#"( {2,}|\\)\n"#, in: s) { _ in self.hold("<br>\n") }

        // Code spans
        s = replace(#"(`+)(.+?)\1"#, in: s) { g in
            self.hold("<code>\(self.escape(g[2].trimmingCharacters(in: .whitespaces)))</code>")
        }

        // Backslash escapes
        s = replace(#"\\([\\`*_{}\[\]()#+\-.!>~|<])"#, in: s) { g in self.hold(self.escape(g[1])) }

        s = escape(s)

        // Autolinks <https://...>
        s = replace(#"&lt;((?:https?|mailto):[^\s&]+)&gt;"#, in: s) { g in
            self.hold("<a href=\"\(g[1])\">\(g[1])</a>")
        }

        // Images
        s = replace(#"!\[([^\]]*)\]\(\s*([^)\s]+)(?:\s+&quot;(.*?)&quot;)?\s*\)"#, in: s) { g in
            let title = g[3].isEmpty ? "" : " title=\"\(g[3])\""
            return self.hold("<img src=\"\(g[2])\" alt=\"\(g[1])\"\(title)>")
        }

        // Links (text stays in place so emphasis still applies to it)
        s = replace(#"\[([^\]]+)\]\(\s*([^)\s]+)(?:\s+&quot;(.*?)&quot;)?\s*\)"#, in: s) { g in
            let title = g[3].isEmpty ? "" : " title=\"\(g[3])\""
            return self.hold("<a href=\"\(g[2])\"\(title)>") + g[1] + self.hold("</a>")
        }

        // Bare URLs
        s = replace(#"(?<![\w/])(https?://[^\s<\x{01}]+[^\s<\x{01}.,;:!?)\]'])"#, in: s) { g in
            self.hold("<a href=\"\(g[1])\">\(g[1])</a>")
        }

        // Emphasis
        s = replace(#"\*\*(?!\s)(.+?)(?<!\s)\*\*"#, in: s) { g in "<strong>\(g[1])</strong>" }
        s = replace(#"(?<![\w_])__(?!\s)(.+?)(?<!\s)__(?![\w_])"#, in: s) { g in "<strong>\(g[1])</strong>" }
        s = replace(#"(?<!\*)\*(?![\s*])(.+?)(?<![\s*])\*(?!\*)"#, in: s) { g in "<em>\(g[1])</em>" }
        s = replace(#"(?<![\w_])_(?![\s_])(.+?)(?<![\s_])_(?![\w_])"#, in: s) { g in "<em>\(g[1])</em>" }
        s = replace(#"~~(?!\s)(.+?)(?<!\s)~~"#, in: s) { g in "<del>\(g[1])</del>" }

        // Restore protected fragments
        return replace(#"\x{01}(\d+)\x{02}"#, in: s) { g in self.placeholders[Int(g[1])!] }
    }

    private func hold(_ html: String) -> String {
        placeholders.append(html)
        return "\u{1}\(placeholders.count - 1)\u{2}"
    }

    // MARK: - Helpers

    func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private func match(_ pattern: String, _ s: String) -> Range<String.Index>? {
        s.range(of: pattern, options: .regularExpression)
    }

    private static var regexCache: [String: NSRegularExpression] = [:]

    /// Regex replace where the template is a closure receiving capture groups (missing groups are "").
    private func replace(_ pattern: String, in s: String, _ transform: ([String]) -> String) -> String {
        let regex: NSRegularExpression
        if let cached = Self.regexCache[pattern] {
            regex = cached
        } else {
            regex = try! NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators])
            Self.regexCache[pattern] = regex
        }
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in regex.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let groups = (0..<m.numberOfRanges).map { idx -> String in
                let r = m.range(at: idx)
                return r.location == NSNotFound ? "" : ns.substring(with: r)
            }
            out += transform(groups)
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }
}

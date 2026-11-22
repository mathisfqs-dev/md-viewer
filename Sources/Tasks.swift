// Clickable task list checkboxes: the only thing MDViewer ever writes to a document.
// A click overwrites the single byte between the brackets, so everything else in the file
// (line endings, encoding, whitespace, permissions) is left as it was.

import Foundation

enum TaskToggleError: LocalizedError {
    case fileChanged, notATask

    var errorDescription: String? {
        switch self {
        case .fileChanged: return "the file changed, try again"
        case .notATask: return "no checkbox found on that line"
        }
    }
}

enum TaskList {
    /// Any mix of quote and list markers, then the checkbox. Matched on Latin-1, where one character
    /// is one byte (hence the spelled-out BOM), so match offsets are byte offsets.
    private static let marker = try! NSRegularExpression(
        pattern: #"^(?:\xEF\xBB\xBF)?(?:[ \t>]|(?:[-*+]|[0-9]{1,9}[.)])[ \t])*\[([ xX])\](?=[ \t\r]|$)"#)

    /// Sets the checkbox on a 1-based line, provided the file still holds `expected`.
    /// Returns the file's new contents.
    static func set(checked: Bool, line: Int, in url: URL, expected: Data) throws -> Data {
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }

        var data = try file.readToEnd() ?? Data()
        guard data == expected else { throw TaskToggleError.fileChanged }

        let lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        guard lines.indices.contains(line - 1),
              let text = String(data: lines[line - 1], encoding: .isoLatin1),
              let match = marker.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count))
        else { throw TaskToggleError.notATask }

        let offset = lines[line - 1].startIndex + match.range(at: 1).location
        let wasChecked = data[offset] != UInt8(ascii: " ")
        guard wasChecked != checked else { return data }

        let byte = UInt8(ascii: checked ? "x" : " ")
        try file.seek(toOffset: UInt64(offset))
        try file.write(contentsOf: Data([byte]))
        data[offset] = byte
        return data
    }
}

let taskScript = #"""
(() => {
  const content = document.getElementById('content');
  const BOX = 'input[data-task]';
  // A selection left over from before would pop up the comment box on mouseup.
  content.addEventListener('mousedown', e => {
    if (e.target.matches(BOX)) getSelection().removeAllRanges();
  });
  content.addEventListener('change', e => {
    if (!e.target.matches(BOX)) return;
    window.webkit.messageHandlers.mdv.postMessage({
      type: 'task',
      line: Number(e.target.dataset.task),
      checked: e.target.checked,
      revision: Number(content.dataset.revision),
    });
  });
})();
"""#

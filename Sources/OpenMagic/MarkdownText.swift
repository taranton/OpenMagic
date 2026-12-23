import SwiftUI

/// Renders the assistant's Markdown:
/// **bold**, *italic*, `code`, bullet/numbered lists, and headings — instead
/// of showing raw asterisks and hashes.
///
/// SwiftUI's `Text(AttributedString(markdown:))` only handles *inline* markup
/// and collapses newlines, so it's wrong for multi-line AI output (summaries,
/// lists). This view splits the text into block-level lines and renders each
/// with inline markdown, preserving paragraph/list structure.
struct MarkdownText: View {
    let raw: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                block.view
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    // MARK: - Block parsing

    private enum Block {
        case heading(level: Int, text: String)
        case bullet(text: String)
        case numbered(marker: String, text: String)
        case paragraph(text: String)
        case table(rows: [[String]])
        case blank

        @ViewBuilder var view: some View {
            switch self {
            case .heading(let level, let text):
                inline(text)
                    .font(level <= 1 ? .title3.bold() : (level == 2 ? .headline : .subheadline.bold()))
                    .padding(.top, 2)
            case .bullet(let text):
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("•").foregroundStyle(.secondary)
                    inline(text).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            case .numbered(let marker, let text):
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(marker).foregroundStyle(.secondary).monospacedDigit()
                    inline(text).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            case .paragraph(let text):
                // A long paragraph was cut to "…" when the parent proposed too little height.
                inline(text).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            case .table(let rows):
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                inline(cell)
                                    .font(i == 0 ? .callout.bold() : .callout)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if i == 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                    }
                }
                .padding(10)
                .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.vertical, 4)
            case .blank:
                Spacer().frame(height: 4)
            }
        }

        /// Inline markdown (bold/italic/code/links) for a single logical line.
        private func inline(_ s: String) -> Text {
            if let attr = try? AttributedString(
                markdown: s,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            ) {
                var attr = attr
                attr.link = nil          // the model wrote it: shown, not clickable
                return Text(attr)
            }
            return Text(s)
        }
    }

    /// Consecutive "| a | b |" lines become one table; the "|---|" separator line is dropped.
    private var blocks: [Block] {
        var out: [Block] = []
        var rows: [[String]] = []
        func flush() {
            if !rows.isEmpty { out.append(.table(rows: rows)); rows = [] }
        }
        for b in lineBlocks {
            if case .paragraph(let t) = b, t.hasPrefix("|"), t.hasSuffix("|"), t.count > 2 {
                let cells = t.dropFirst().dropLast().components(separatedBy: "|")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                if cells.allSatisfy({ $0.allSatisfy { "-: ".contains($0) } }) { continue }
                rows.append(cells)
            } else {
                flush()
                out.append(b)
            }
        }
        flush()
        return out
    }

    private var lineBlocks: [Block] {
        raw.components(separatedBy: "\n").map { line -> Block in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { return .blank }

            // Headings: #, ##, ###
            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix(while: { $0 == "#" })
                let text = trimmed.dropFirst(hashes.count).trimmingCharacters(in: .whitespaces)
                return .heading(level: hashes.count, text: text)
            }
            // Bullets: -, *, •  (but not bold "**" which starts a paragraph)
            if (trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ")) {
                return .bullet(text: String(trimmed.dropFirst(2)))
            }
            // Numbered: "1. ", "2) "
            if let marker = numberedMarker(trimmed) {
                let body = String(trimmed.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
                return .numbered(marker: marker.trimmingCharacters(in: .whitespaces), text: body)
            }
            return .paragraph(text: trimmed)
        }
    }

    /// Detects a leading "N." or "N)" list marker and returns it (with trailing space).
    private func numberedMarker(_ s: String) -> String? {
        var idx = s.startIndex
        var digits = ""
        while idx < s.endIndex, s[idx].isNumber { digits.append(s[idx]); idx = s.index(after: idx) }
        guard !digits.isEmpty, idx < s.endIndex else { return nil }
        let sep = s[idx]
        guard sep == "." || sep == ")" else { return nil }
        let after = s.index(after: idx)
        guard after < s.endIndex, s[after] == " " else { return nil }
        return "\(digits)\(sep) "
    }
}

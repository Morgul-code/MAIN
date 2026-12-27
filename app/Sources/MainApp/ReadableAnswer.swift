import AppKit
import SwiftUI
import MainCore

@MainActor enum CodeBlockClipboard {
    /// Injectable sink keeps tests independent of the actual user clipboard.
    /// No shell, process execution, URL or model call is reachable here.
    @discardableResult static func copy(_ block: AnswerBlock, to write: (String) -> Void) -> Bool {
        guard block.kind == .code, let payload = block.codeCopyText else { return false }
        write(payload)
        return true
    }
}

/// Native noninteractive formatting for model replies. Message/transcript
/// copy remains the original source, not a reconstruction of this view.
struct ReadableAnswer: View {
    let source: String
    @State private var copiedCodeIndex: Int?

    var body: some View {
        let blocks = AnswerPresentation.blocks(source)
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                switch block.kind {
                case .heading:
                    Text(Content.answerText(block.text)).font(.headline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 3)
                case .paragraph:
                    prose(block.text)
                case .literal:
                    // A malformed or excessive table, unclosed fence, or
                    // unsupported TeX must remain literal, including markers.
                    Text(verbatim: block.text).font(.system(.callout, design: .monospaced))
                        .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                case .list:
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: block.detail).foregroundStyle(Theme.accent).font(.callout.weight(.medium))
                        prose(block.text)
                    }
                case .quote:
                    HStack(alignment: .top, spacing: 9) {
                        Capsule().fill(Theme.accent.opacity(0.65)).frame(width: 3)
                        prose(block.text).foregroundStyle(Theme.secondary)
                    }.fixedSize(horizontal: false, vertical: true)
                case .code:
                    codeBlock(block, index: index)
                case .table:
                    if let table = block.table { NativeAnswerTable(table: table) }
                    else { Text(verbatim: block.text).textSelection(.enabled) }
                case .math:
                    ScrollView(.horizontal) {
                        Text(verbatim: block.text).font(.system(.title3, design: .serif))
                            .textSelection(.enabled).fixedSize(horizontal: true, vertical: false)
                    }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.rail, in: RoundedRectangle(cornerRadius: 9))
                case .fraction:
                    ScrollView(.horizontal) {
                        VStack(spacing: 3) {
                            Text(verbatim: block.text)
                            Rectangle().fill(Theme.secondary).frame(height: 1)
                            Text(verbatim: block.detail)
                        }.font(.system(.title3, design: .serif)).fixedSize(horizontal: true, vertical: true)
                            .textSelection(.enabled)
                    }.padding(10)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
            .onChange(of: source) { copiedCodeIndex = nil }
    }

    private func prose(_ text: String) -> some View {
        Text(Content.answerText(AnswerPresentation.inlineMath(text))).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
    }

    private func codeBlock(_ block: AnswerBlock, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(verbatim: block.detail.isEmpty ? "Код" : block.detail)
                    .font(.caption2.weight(.semibold)).foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    if CodeBlockClipboard.copy(block, to: { payload in
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(payload, forType: .string)
                    }) { copiedCodeIndex = index }
                } label: {
                    Label(copiedCodeIndex == index ? "Скопировано" : "Копировать код",
                          systemImage: copiedCodeIndex == index ? "checkmark" : "doc.on.doc")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(copiedCodeIndex == index ? Theme.accent : Theme.secondary)
                }.buttonStyle(.borderless)
                    .disabled(block.codeCopyText == nil)
                    .help("Копировать исходный код с отступами и переводами строк. Не выполнять.")
                    .accessibilityLabel("Копировать блок кода \(index + 1)")
            }
            ScrollView(.horizontal) {
                Text(verbatim: block.text).font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled).fixedSize()
            }
        }.padding(10).background(Theme.rail, in: RoundedRectangle(cornerRadius: 9))
    }
}

/// Bounded plain-text table; the parser has already validated rectangular
/// shape, column count, row count, and cell size. No attributed URLs,
/// web views, HTML parsing or executable controls are involved.
private struct NativeAnswerTable: View {
    let table: AnswerTable

    var body: some View {
        let widths = columnWidths
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                row(table.headers, widths: widths, header: true)
                    .background(Theme.control.opacity(0.28))
                ForEach(Array(table.rows.enumerated()), id: \.offset) { index, cells in
                    Rectangle().fill(Theme.stroke).frame(height: 1)
                    row(cells, widths: widths, header: false)
                        .background(index.isMultiple(of: 2) ? Theme.rail : Theme.panel.opacity(0.55))
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.stroke, lineWidth: 1))
            .padding(.bottom, 2)
        }
        .textSelection(.enabled)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Таблица: \(table.headers.count) столбцов, \(table.rows.count) строк")
    }

    // Fixed column widths keep every row aligned. Width is bounded so long
    // values wrap and wide tables scroll, rather than stretching the chat.
    private var columnWidths: [CGFloat] {
        table.headers.indices.map { index in
            let count = ([table.headers[index]] + table.rows.map { $0[index] })
                .map { min(40, $0.count) }.max() ?? 10
            return CGFloat(min(280, max(100, 24 + count * 7)))
        }
    }

    private func row(_ cells: [String], widths: [CGFloat], header: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(cells.indices, id: \.self) { col in
                if col > 0 { Rectangle().fill(Theme.stroke).frame(width: 1) }
                Text(verbatim: AnswerPresentation.inlineMath(cells[col]))
                    .font(header ? .callout.weight(.semibold) : .callout)
                    .foregroundStyle(header ? Theme.accent : Color.primary)
                    .multilineTextAlignment(textAlignment(table.alignments[col]))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: widths[col], alignment: viewAlignment(table.alignments[col]))
                    .padding(.horizontal, 10).padding(.vertical, 9)
                    .textSelection(.enabled)
            }
        }
        .fixedSize(horizontal: true, vertical: true)
    }

    private func textAlignment(_ alignment: AnswerTable.Alignment) -> TextAlignment {
        switch alignment { case .leading: .leading; case .center: .center; case .trailing: .trailing }
    }
    private func viewAlignment(_ alignment: AnswerTable.Alignment) -> Alignment {
        switch alignment { case .leading: .leading; case .center: .center; case .trailing: .trailing }
    }
}

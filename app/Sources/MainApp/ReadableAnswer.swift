import SwiftUI
import MainCore

/// Native noninteractive formatting for model replies. The copy buttons still
/// copy the original reply, including Markdown and TeX.
struct ReadableAnswer: View {
    let source: String

    var body: some View {
        let blocks = AnswerPresentation.blocks(source)
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block.kind {
                case .heading:
                    Text(Content.answerText(block.text)).font(.headline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 3)
                case .paragraph:
                    prose(block.text)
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
                    VStack(alignment: .leading, spacing: 6) {
                        if !block.detail.isEmpty {
                            Text(verbatim: block.detail).font(.caption2.weight(.semibold)).foregroundStyle(Theme.secondary)
                        }
                        ScrollView(.horizontal) {
                            Text(verbatim: block.text).font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled).fixedSize()
                        }
                    }.padding(10).background(Theme.rail, in: RoundedRectangle(cornerRadius: 9))
                case .math:
                    Text(verbatim: block.text).font(.system(.title3, design: .serif))
                        .textSelection(.enabled).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.rail, in: RoundedRectangle(cornerRadius: 9))
                case .fraction:
                    VStack(spacing: 3) {
                        Text(verbatim: block.text)
                        Rectangle().fill(Theme.secondary).frame(height: 1)
                        Text(verbatim: block.detail)
                    }.font(.system(.title3, design: .serif)).fixedSize(horizontal: true, vertical: true)
                        .textSelection(.enabled).padding(10)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }

    private func prose(_ text: String) -> some View {
        Text(Content.answerText(AnswerPresentation.inlineMath(text))).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
    }
}

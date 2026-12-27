import MainCore
import SwiftUI

@MainActor extension Client {
    /// Real configured providers only; no remote discovery or generation.
    var modelProviderRegistry: ModelProviderRegistry {
        .init(adapters: [local, plan, gemini, openRouter, mock])
    }

    var currentModelDescriptor: ModelProviderDescriptor? {
        guard let descriptor = (chat.provider as? any DescribedModelProvider)?.modelDescriptor,
              let resolved = modelProviderRegistry.resolve(descriptor.id, requireReady: false),
              resolved === chat.provider else { return nil }
        return descriptor
    }

    /// The observed adapter and exact model in the picker must still be
    /// active. Switching options never sends/clears a draft or an account.
    func chooseReasoningEffort(_ effort: ModelReasoningEffort, expected: ModelProviderDescriptor) throws {
        guard !locked, !inLab, !confidential, chat.reviewedContextDraft == nil,
              let descriptor = currentModelDescriptor, descriptor == expected,
              descriptor.ready, descriptor.reasoningEfforts.contains(effort),
              let adapter = modelProviderRegistry.resolve(descriptor.id), adapter === chat.provider
        else { throw Failure.denied }
        try adapter.setReasoningEffort(effort)
        problem = nil
    }
}

@MainActor struct ModelReasoningControl: View {
    @Bindable var main: Client
    let compact: Bool
    var body: some View {
        if let descriptor = main.currentModelDescriptor, descriptor.reasoningEfforts.count > 1 {
            Menu {
                ForEach(descriptor.reasoningEfforts, id: \.self) { effort in
                    Button {
                        do { try main.chooseReasoningEffort(effort, expected: descriptor) }
                        catch { main.problem = Failure.safe(error); main.notice = Failure.safe(error).message }
                    } label: {
                        if descriptor.reasoningEffort == effort {
                            Label(effort.title, systemImage: "checkmark")
                        } else { Text(effort.title) }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "brain.head.profile").font(.caption)
                    Text(compact ? descriptor.reasoningEffort.title : "Размышления · " + descriptor.reasoningEffort.title)
                        .font(.callout.weight(.medium)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                }.padding(.horizontal, 8).frame(height: 34)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 9))
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).tint(Theme.accent)
                .fixedSize(horizontal: true, vertical: false)
                .disabled(main.locked || main.confidential || main.inLab || !descriptor.ready || main.chat.reviewedContextDraft != nil)
                .accessibilityLabel("Уровень размышлений").accessibilityValue(descriptor.reasoningEffort.title)
                .help("Обычный чат · " + descriptor.reasoningEffort.title + ". Большая глубина может быстрее расходовать лимит ChatGPT.")
        } else if !compact {
            Text("Для этой модели нет подтверждённого управления размышлениями. Используется режим поставщика.")
                .font(.caption).foregroundStyle(Theme.secondary)
        }
    }
}

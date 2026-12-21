import SwiftUI
import Translation   // macOS 14+; weak-linked so the binary runs on macOS 13

// MARK: – Language catalogue (always available)

struct TranslationLanguage: Identifiable {
    let id: String   // BCP-47
    let name: String

    static let supported: [TranslationLanguage] = [
        .init(id: "ar",      name: "Arabic"),
        .init(id: "zh-Hans", name: "Chinese (Simplified)"),
        .init(id: "zh-Hant", name: "Chinese (Traditional)"),
        .init(id: "nl",      name: "Dutch"),
        .init(id: "en",      name: "English"),
        .init(id: "fr",      name: "French"),
        .init(id: "de",      name: "German"),
        .init(id: "id",      name: "Indonesian"),
        .init(id: "it",      name: "Italian"),
        .init(id: "ja",      name: "Japanese"),
        .init(id: "ko",      name: "Korean"),
        .init(id: "pl",      name: "Polish"),
        .init(id: "pt",      name: "Portuguese"),
        .init(id: "ru",      name: "Russian"),
        .init(id: "es",      name: "Spanish"),
        .init(id: "th",      name: "Thai"),
        .init(id: "tr",      name: "Turkish"),
        .init(id: "uk",      name: "Ukrainian"),
        .init(id: "vi",      name: "Vietnamese"),
    ]
}

// MARK: – Translation bridge (macOS 14+)

@available(macOS 15, *)
@MainActor
final class TranslationBridge: ObservableObject {
    struct Request {
        let id: UUID
        let config: TranslationSession.Configuration
        let text: String
        let completion: CheckedContinuation<String, Error>
    }
    @Published private(set) var request: Request?

    func translate(_ text: String, targetLanguageBCP47: String) async throws -> String {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { completion in
                request?.completion.resume(throwing: CancellationError())
                request = Request(id: id, config: .init(source: nil, target: .init(identifier: targetLanguageBCP47)),
                                  text: text, completion: completion)
            }
        } onCancel: {
            Task { @MainActor in self.finish(id, .failure(CancellationError())) }
        }
    }

    func perform(_ id: UUID, session: TranslationSession) async {
        guard let request, request.id == id, !Task.isCancelled else { return }
        do {
            let response = try await session.translate(request.text)
            finish(id, .success(response.targetText))
        } catch {
            finish(id, .failure(error))
        }
    }

    private func finish(_ id: UUID, _ result: Result<String, Error>) {
        guard let pending = request, pending.id == id else { return }
        request = nil
        pending.completion.resume(with: result)
    }
}

// MARK: – Hidden host view (macOS 14+)

@available(macOS 15, *)
struct TranslationBackgroundView: View {
    @ObservedObject var bridge: TranslationBridge

    var body: some View {
        let pending = bridge.request
        Color.clear
            .frame(width: 1, height: 1)
            .translationTask(pending?.config) { session in
                if let pending { await bridge.perform(pending.id, session: session) }
            }
            .id(pending?.id)
    }
}

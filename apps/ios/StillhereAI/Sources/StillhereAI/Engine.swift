// Runs the two models with MLX: the embedder (for library search) and the chat model.

import Foundation
import MLX
import MLXEmbedders
import MLXLLM
import MLXLMCommon

public final class Engine: @unchecked Sendable {
    private var embedder: EmbedderModelContainer?
    private var chat: ModelContainer?
    private let lock = NSLock()

    public init() {}

    public var hasEmbedder: Bool { lock.withLock { embedder != nil } }
    public var hasChat: Bool { lock.withLock { chat != nil } }

    public func loadEmbedder(from folder: URL) async throws {
        let c = try await EmbedderModelFactory.shared.loadContainer(from: folder, using: FolderTokenizerLoader())
        lock.withLock { embedder = c }
    }

    public func loadChat(from folder: URL) async throws {
        let c = try await LLMModelFactory.shared.loadContainer(from: folder, using: FolderTokenizerLoader())
        lock.withLock { chat = c }
    }

    /// A unit-length embedding of `text`: the last token's hidden state, as Qwen3-Embedding is meant to be pooled.
    public func embed(_ text: String) async throws -> [Float] {
        guard let embedder = lock.withLock({ embedder }) else { throw AIError("The search model isn't loaded.") }
        return await embedder.perform { context in
            let tokens = context.tokenizer.encode(text: text, addSpecialTokens: true)
            let out = context.model(MLXArray(tokens).expandedDimensions(axis: 0), positionIds: nil, tokenTypeIds: nil, attentionMask: nil)
            let last = out.hiddenStates![0..., -1, 0...]
            let unit = last / sqrt(sum(last * last, axis: -1, keepDims: true))
            eval(unit)
            return unit.asArray(Float.self)
        }
    }

    public struct Stats: Sendable {
        public let promptTokens, answerTokens: Int
        public let readSeconds, writeSeconds: Double
        public let truncated: Bool
    }

    public enum Event: Sendable {
        case text(String)
        case done(Stats)
    }

    /// Streams the answer to `messages` ([{role, content}]). Cancel the consuming task to stop early.
    public func respond(_ messages: [[String: String]], maxTokens: Int = 1200) -> AsyncThrowingStream<Event, Error> {
        AsyncThrowingStream { cont in
            let task = Task {
                do {
                    guard let chat = lock.withLock({ chat }) else { throw AIError("The AI isn't loaded yet.") }
                    // Same sampling as the desktop's Ollama request; no thinking, like 'think': False there.
                    let params = GenerateParameters(maxTokens: maxTokens, temperature: 0.3, topP: 0.8, topK: 20,
                                                    presencePenalty: 0.5, presenceContextSize: 64)   // Ollama's repeat_last_n
                    let input = UserInput(messages: messages.map { $0 as [String: any Sendable] },
                                          additionalContext: ["enable_thinking": false])
                    let prepared = try await chat.prepare(input: input)
                    for await g in try await chat.generate(input: prepared, parameters: params) {
                        try Task.checkCancellation()
                        switch g {
                        case .chunk(let t): cont.yield(.text(t))
                        case .info(let i):
                            cont.yield(.done(Stats(promptTokens: i.promptTokenCount, answerTokens: i.generationTokenCount,
                                                   readSeconds: i.promptTime, writeSeconds: i.generateTime,
                                                   truncated: i.stopReason == .length)))
                        default: break
                        }
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }
}

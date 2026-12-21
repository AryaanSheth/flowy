import Foundation
import Hub
import Tokenizers
import WhisperKit

// WhisperKit's default tokenizer loader retries malformed local assets on the Hub,
// even with download:false. Supply the folder-only tokenizer before loading Core ML.
private struct WorkspaceTokenizer: WhisperTokenizer {
    let base: any Tokenizer
    let specialTokens: SpecialTokens
    let allLanguageTokens: Set<Int>

    init(_ tokenizer: any Tokenizer) throws {
        func id(_ token: String) throws -> Int {
            guard let value = tokenizer.convertTokenToId(token),
                  tokenizer.convertIdToToken(value) == token else {
                throw FloweyFileTranscriptionError.modelNotReady
            }
            return value
        }
        base = tokenizer
        specialTokens = try SpecialTokens(
            endToken: id("<|endoftext|>"), englishToken: id("<|en|>"),
            noSpeechToken: id("<|nocaptions|>"), noTimestampsToken: id("<|notimestamps|>"),
            specialTokenBegin: id("<|endoftext|>"), startOfPreviousToken: id("<|startofprev|>"),
            startOfTranscriptToken: id("<|startoftranscript|>"), timeTokenBegin: id("<|0.00|>"),
            transcribeToken: id("<|transcribe|>"), translateToken: id("<|translate|>"),
            whitespaceToken: id("Ġ")
        )
        allLanguageTokens = Set(Constants.languages.values.compactMap { code in
            try? id("<|\(code)|>")
        })
    }

    func encode(text: String) -> [Int] { base.encode(text: text) }
    func decode(tokens: [Int]) -> String { base.decode(tokens: tokens) }
    func convertTokenToId(_ token: String) -> Int? { base.convertTokenToId(token) }
    func convertIdToToken(_ id: Int) -> String? { base.convertIdToToken(id) }

    // Plain transcript only. Do not infer word boundaries or word timestamps.
    func splitToWordTokens(tokenIds: [Int]) -> (words: [String], wordTokens: [[Int]]) {
        ([decode(tokens: tokenIds)], [tokenIds])
    }
}

enum LocalWorkspaceModel {
    static func prepare(folder: URL) async throws -> WhisperKit {
        guard folder.isFileURL else { throw FloweyFileTranscriptionError.modelNotReady }
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        try Task.checkCancellation()
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isUbiquitousItemKey, .volumeIsLocalKey]
        func check(_ url: URL) throws {
            let values = try url.resourceValues(forKeys: keys)
            guard values.volumeIsLocal == true, values.isSymbolicLink != true,
                  values.isUbiquitousItem != true
            else { throw FloweyFileTranscriptionError.modelNotReady }
        }
        try check(folder)
        for name in ["MelSpectrogram.mlmodelc", "AudioEncoder.mlmodelc", "TextDecoder.mlmodelc",
                     "tokenizer.json", "tokenizer_config.json"] {
            try check(folder.appendingPathComponent(name))
        }
        func configuration(_ name: String) throws -> Config {
            let url = folder.appendingPathComponent(name)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, let size = values.fileSize, size <= 32_000_000,
                  let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [NSString: Any]
            else { throw FloweyFileTranscriptionError.modelNotReady }
            return Config(object)
        }
        let data = try configuration("tokenizer.json")
        let config = try configuration("tokenizer_config.json")
        // The pinned BPE parser indexes both halves of each merge without checking.
        guard ["WhisperTokenizer", "WhisperTokenizerFast"].contains(config.tokenizerClass.string(or: "")),
              let merges = data["model"]["merges"].array(), !merges.isEmpty,
              merges.allSatisfy({ merge in
                  if let text = merge.string() { return text.contains(" ") }
                  guard let pair = merge.array() else { return false }
                  return pair.count == 2 && pair.allSatisfy { $0.string() != nil }
              }) else { throw FloweyFileTranscriptionError.modelNotReady }
        let tokenizer = try WorkspaceTokenizer(PreTrainedTokenizer(tokenizerConfig: config, tokenizerData: data))
        try Task.checkCancellation()
        let kit = try await WhisperKit(WhisperKitConfig(
            modelFolder: folder.path, verbose: false, prewarm: false, load: false, download: false
        ))
        kit.tokenizer = tokenizer
        try await kit.loadModels()
        try Task.checkCancellation()
        guard kit.modelState == .loaded, kit.tokenizer != nil,
              let size = kit.textDecoder.logitsSize, [51865, 51866].contains(size),
              tokenizer.specialTokens.timeTokenBegin + 1501 == size else {
            throw FloweyFileTranscriptionError.modelNotReady
        }
        kit.textDecoder.isModelMultilingual = true
        return kit
    }
}

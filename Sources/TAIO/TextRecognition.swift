import Foundation
import Vision

enum TextRecognition {
    static func recognize(_ data: Data) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let supported = try request.supportedRecognitionLanguages()
        let preferred = ["ja": "ja-JP", "ko": "ko-KR", "en": "en-US"][L10n.current.language]
            ?? L10n.current.language
        let candidates = [preferred, "zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"]
        var seen = Set<String>()
        let languages = candidates.filter { supported.contains($0) && seen.insert($0).inserted }
        if !languages.isEmpty { request.recognitionLanguages = languages }
        try VNImageRequestHandler(data: data).perform([request])
        return request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n") ?? ""
    }
}

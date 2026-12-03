import Foundation
import Vision

var recognized: [[String]] = []
for argument in CommandLine.arguments.dropFirst() {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    request.recognitionLanguages = ["en-US"]
    let image = URL(fileURLWithPath: argument)
    try VNImageRequestHandler(url: image).perform([request])
    recognized.append(request.results?.compactMap { $0.topCandidates(1).first?.string } ?? [])
}
let output = try JSONEncoder().encode(recognized)
print(String(decoding: output, as: UTF8.self))

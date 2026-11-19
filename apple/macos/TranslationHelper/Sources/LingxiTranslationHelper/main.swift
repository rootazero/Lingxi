import Foundation
import HYMTBridge

let outputLock = NSLock()
let worker = DispatchQueue(label: "Lingxi.translation.inference")
let languages = ["zh": "Chinese", "en": "English", "ja": "Japanese", "ko": "Korean", "fr": "French", "de": "German", "es": "Spanish", "pt": "Portuguese", "ru": "Russian", "it": "Italian", "ar": "Arabic", "hi": "Hindi", "th": "Thai", "vi": "Vietnamese"]

func send(_ value: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else { return }
    outputLock.lock()
    defer { outputLock.unlock() }
    FileHandle.standardOutput.write(data + Data([10]))
}

// stdin owns commands while one worker owns all native weights/context. Cancellation
// is atomic, so it remains responsive during prefill, token decoding, and model load.
while let line = readLine() {
    guard line.utf8.count <= 131072, let data = line.data(using: .utf8),
          let command = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let type = command["command"] as? String else { continue }
    if type == "cancel" { _ = hymt_cancel(); continue }
    guard type == "translate", let path = command["model_path"] as? String,
          let request = command["request"] as? [String: Any],
          let source = request["source"] as? String, !source.isEmpty, source.unicodeScalars.count <= 4096,
          let target = request["target_language"] as? String, let language = languages[target],
          let id = request["request_id"] as? NSNumber, let generation = request["generation"] as? NSNumber,
          let requestData = try? JSONSerialization.data(withJSONObject: request) else { continue }
    let requestID = id.uint64Value
    let requestGeneration = generation.uint64Value
    let expected = hymt_cancel()
    worker.async {
        guard hymt_epoch() == expected,
              let request = try? JSONSerialization.jsonObject(with: requestData) as? [String: Any] else { return }
        // Request IDs are local to a Rust controller; preserve the whole identity
        // so a buffered reply cannot be adopted by another controller's request.
        let identity: [String: Any] = ["request_id": requestID, "generation": requestGeneration, "request": request]
        send(identity.merging(["type": "phase", "phase": "loading"]) { _, new in new })
        guard hymt_load(path, expected) == 0 else {
            if hymt_epoch() == expected { send(identity.merging(["type": "error", "code": "load_failed"]) { _, new in new }) }
            return
        }
        guard hymt_epoch() == expected else { return }
        send(identity.merging(["type": "phase", "phase": "ready"]) { _, new in new })
        let message = "Translate the following segment into \(language), without additional explanation.\n\(source)"
        let prompt = "<｜hy_begin▁of▁sentence｜><｜hy_User｜>\(message)<｜hy_Assistant｜>"
        guard let output = hymt_translate(prompt, expected) else {
            if hymt_epoch() == expected { send(identity.merging(["type": "error", "code": "inference_failed"]) { _, new in new }) }
            return
        }
        defer { hymt_release_text(output) }
        guard hymt_epoch() == expected, let text = String(validatingCString: output),
              !text.isEmpty, text.unicodeScalars.count <= 16384 else { return }
        send(identity.merging(["type": "result", "text": text]) { _, new in new })
    }
}
_ = hymt_cancel()
worker.sync { hymt_unload() }

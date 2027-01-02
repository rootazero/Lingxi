#include "protocol.h"
#include "sherpa-onnx/c-api/c-api.h"
#include <CommonCrypto/CommonDigest.h>
#include <fstream>
#include <memory>
#include <vector>

namespace {
// Match all four files of the experimental bilingual X-ASR 960 ms release before
// passing any to ONNX Runtime. A same-named monolingual or partial model is invalid.
bool matches(const std::string &path, const std::string &expected) {
    std::ifstream file(path, std::ios::binary);
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    char chunk[65536];
    while (file.read(chunk, sizeof(chunk)) || file.gcount())
        CC_SHA256_Update(&context, chunk, static_cast<CC_LONG>(file.gcount()));
    if (!file.eof()) return false;
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(hash, &context);
    std::string actual;
    constexpr char hex[] = "0123456789abcdef";
    for (auto byte : hash) {
        actual += hex[byte >> 4];
        actual += hex[byte & 15];
    }
    return actual == expected;
}

const SherpaOnnxOnlineRecognizer *load(const std::string &request) {
    if ((request.compare(0, 2, "zh") && request.compare(0, 2, "en")) ||
        request[2] != '\0' || request[3] != '/' || request.find('\0', 3) != std::string::npos) return nullptr;
    const auto directory = request.substr(3) + "/";
    const auto encoder = directory + "encoder.int8.onnx", decoder = directory + "decoder.onnx";
    const auto joiner = directory + "joiner.int8.onnx", tokens = directory + "tokens.txt";
    if (!matches(tokens, "b818a60878b9aae978cbb8ad594acbd403d76d1af2e31ef4197c84e2dbdba27c") ||
        !matches(decoder, "a1cbc9eac2d5e3fb6617a218c67ad6daaa7f4e0fd225f08b2c22ab0413c8c257") ||
        !matches(joiner, "aedb7fa697b2ab43f20499826fff7c997eea7d67db77be97769aeeeb726e63b3") ||
        !matches(encoder, "017e3cf23097302dbc57ebd72cf4a209cf55c367920669e2d9ce9c0381a96ddd")) return nullptr;
    SherpaOnnxOnlineRecognizerConfig config{};
    config.feat_config.sample_rate = 16000;
    config.feat_config.feature_dim = 80;
    config.model_config.transducer.encoder = encoder.c_str();
    config.model_config.transducer.decoder = decoder.c_str();
    config.model_config.transducer.joiner = joiner.c_str();
    config.model_config.tokens = tokens.c_str();
    config.model_config.num_threads = 2;
    config.model_config.provider = "cpu";
    config.decoding_method = "modified_beam_search";
    config.max_active_paths = 4;
    return SherpaOnnxCreateOnlineRecognizer(&config);
}
} // namespace

int main() {
    using namespace voice;
    Channel channel;
    Kind kind;
    std::string payload, previous;
    if (!channel.read(true, kind, payload)) return 1;
    auto recognizer = std::unique_ptr<const SherpaOnnxOnlineRecognizer, decltype(&SherpaOnnxDestroyOnlineRecognizer)>(
        load(payload), SherpaOnnxDestroyOnlineRecognizer);
    if (!recognizer) { channel.reply(error, "model"); return 1; }
    auto stream = std::unique_ptr<const SherpaOnnxOnlineStream, decltype(&SherpaOnnxDestroyOnlineStream)>(
        SherpaOnnxCreateOnlineStream(recognizer.get()), SherpaOnnxDestroyOnlineStream);
    if (!stream) { channel.reply(error, "stream"); return 1; }
    if (!channel.reply(ready)) return 1;
    std::vector<float> samples;
    while (channel.read(false, kind, payload)) {
        if (kind == cancel) return 0;
        if (kind == end) {
            // Match Linux's 1.5 s flush for the encoder's look-ahead.
            samples.assign(24000, 0);
        } else {
            samples.resize(payload.size() / 2);
            const auto *bytes = reinterpret_cast<const uint8_t *>(payload.data());
            for (size_t i = 0; i < samples.size(); ++i)
                samples[i] = int16_t(bytes[2*i] | (bytes[2*i+1] << 8)) / 32768.f;
        }
        SherpaOnnxOnlineStreamAcceptWaveform(stream.get(), 16000, samples.data(), samples.size());
        if (kind == end) SherpaOnnxOnlineStreamInputFinished(stream.get());
        bool decoded = false;
        while (SherpaOnnxIsOnlineStreamReady(recognizer.get(), stream.get())) {
            SherpaOnnxDecodeOnlineStream(recognizer.get(), stream.get());
            decoded = true;
        }
        std::string text;
        if (decoded || kind == end) {
            const auto *result = SherpaOnnxGetOnlineStreamResult(recognizer.get(), stream.get());
            if (!result) { channel.reply(error, "decode"); return 1; }
            if (result->text) text = result->text;
            SherpaOnnxDestroyOnlineRecognizerResult(result);
        }
        if (kind == end) return channel.reply(finalText, text) ? 0 : 1;
        if (text == previous) text.clear();
        if (!text.empty()) previous = text;
        if (!channel.reply(preview, text)) return 1;
    }
    return 1;
}

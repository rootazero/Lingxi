#pragma once
#include <algorithm>
#include <array>
#include <cstdint>
#include <iostream>
#include <string>

// v1: big-endian payload length, version, kind, 16 opaque take bytes, payload.
// Each audio frame receives one preview (empty if unchanged), bounding in-flight audio.
namespace voice {
enum Kind : uint8_t { prepare = 1, audio, end, cancel, ready, preview, finalText, error };
constexpr uint32_t limit = 65536;
using Header = std::array<uint8_t, 22>;

class Channel {
    Header header{};
public:
    bool read(bool first, Kind &kind, std::string &payload) {
        Header next;
        if (!std::cin.read(reinterpret_cast<char *>(next.data()), next.size())) return false;
        const uint32_t size = (uint32_t(next[0]) << 24) | (next[1] << 16) | (next[2] << 8) | next[3];
        if (next[4] != 1 || size > limit) return false;
        kind = Kind(next[5]);
        if (first) {
            if (kind != prepare || size < 4 || size > 4096) return false;
        } else {
            if (!std::equal(next.begin() + 6, next.end(), header.begin() + 6)) return false;
            if (kind == audio) {
                if (!size || size % 2) return false;
            } else if ((kind != end && kind != cancel) || size) return false;
        }
        header = next;
        payload.resize(size);
        return bool(std::cin.read(payload.data(), size));
    }

    bool reply(Kind kind, const std::string &text = {}) {
        if (text.size() > limit) return false;
        for (int i = 0; i < 4; ++i) header[i] = uint8_t(text.size() >> (24 - 8 * i));
        header[5] = kind;
        std::cout.write(reinterpret_cast<const char *>(header.data()), header.size());
        return bool(std::cout.write(text.data(), text.size()).flush());
    }
};
} // namespace voice

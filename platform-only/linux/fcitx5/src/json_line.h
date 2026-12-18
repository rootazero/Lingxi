// Reads the flat JSON objects `lingxi-voice` prints, one per line, and writes its commands.
// The protocol never nests, so a full JSON library would only add a dependency.
#pragma once

#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <string_view>

namespace lingxi::json {

// Scalars keep their JSON spelling except strings, which are unescaped; `null` is absent.
using Object = std::map<std::string, std::string, std::less<>>;

namespace detail {

inline void skipSpace(std::string_view s, size_t &i) {
    while (i < s.size() && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n')) {
        ++i;
    }
}

inline void appendUtf8(std::string &out, uint32_t cp) {
    if (cp < 0x80) {
        out += static_cast<char>(cp);
    } else if (cp < 0x800) {
        out += static_cast<char>(0xc0 | (cp >> 6));
        out += static_cast<char>(0x80 | (cp & 0x3f));
    } else if (cp < 0x10000) {
        out += static_cast<char>(0xe0 | (cp >> 12));
        out += static_cast<char>(0x80 | ((cp >> 6) & 0x3f));
        out += static_cast<char>(0x80 | (cp & 0x3f));
    } else {
        out += static_cast<char>(0xf0 | (cp >> 18));
        out += static_cast<char>(0x80 | ((cp >> 12) & 0x3f));
        out += static_cast<char>(0x80 | ((cp >> 6) & 0x3f));
        out += static_cast<char>(0x80 | (cp & 0x3f));
    }
}

inline std::optional<uint32_t> hex4(std::string_view s, size_t &i) {
    if (i + 4 > s.size()) {
        return std::nullopt;
    }
    uint32_t v = 0;
    for (size_t end = i + 4; i < end; ++i) {
        const char c = s[i];
        v <<= 4;
        if (c >= '0' && c <= '9') {
            v |= c - '0';
        } else if (c >= 'a' && c <= 'f') {
            v |= c - 'a' + 10;
        } else if (c >= 'A' && c <= 'F') {
            v |= c - 'A' + 10;
        } else {
            return std::nullopt;
        }
    }
    return v;
}

// `i` sits on the opening quote; on success it ends past the closing quote.
inline std::optional<std::string> string(std::string_view s, size_t &i) {
    std::string out;
    for (++i; i < s.size();) {
        const char c = s[i++];
        if (c == '"') {
            return out;
        }
        if (static_cast<unsigned char>(c) < 0x20) {
            return std::nullopt;
        }
        if (c != '\\') {
            out += c;
            continue;
        }
        if (i >= s.size()) {
            return std::nullopt;
        }
        switch (s[i++]) {
        case '"': out += '"'; break;
        case '\\': out += '\\'; break;
        case '/': out += '/'; break;
        case 'b': out += '\b'; break;
        case 'f': out += '\f'; break;
        case 'n': out += '\n'; break;
        case 'r': out += '\r'; break;
        case 't': out += '\t'; break;
        case 'u': {
            auto cp = hex4(s, i);
            if (!cp) {
                return std::nullopt;
            }
            if (*cp >= 0xd800 && *cp < 0xdc00) {
                if (s.substr(i, 2) != "\\u") {
                    return std::nullopt;
                }
                i += 2;
                auto low = hex4(s, i);
                if (!low || *low < 0xdc00 || *low >= 0xe000) {
                    return std::nullopt;
                }
                *cp = 0x10000 + ((*cp - 0xd800) << 10) + (*low - 0xdc00);
            } else if (*cp >= 0xdc00 && *cp < 0xe000) {
                return std::nullopt;
            }
            appendUtf8(out, *cp);
            break;
        }
        default:
            return std::nullopt;
        }
    }
    return std::nullopt;
}

inline bool scalarChar(char c) {
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || c == '-' || c == '+' || c == '.' ||
           c == 'E';
}

} // namespace detail

// Parses one flat object; nested objects or arrays fail the whole line.
inline std::optional<Object> parse(std::string_view s) {
    size_t i = 0;
    detail::skipSpace(s, i);
    if (i >= s.size() || s[i] != '{') {
        return std::nullopt;
    }
    ++i;
    Object object;
    detail::skipSpace(s, i);
    if (i < s.size() && s[i] == '}') {
        ++i;
    } else {
        for (;;) {
            detail::skipSpace(s, i);
            if (i >= s.size() || s[i] != '"') {
                return std::nullopt;
            }
            auto key = detail::string(s, i);
            if (!key) {
                return std::nullopt;
            }
            detail::skipSpace(s, i);
            if (i >= s.size() || s[i] != ':') {
                return std::nullopt;
            }
            ++i;
            detail::skipSpace(s, i);
            if (i >= s.size()) {
                return std::nullopt;
            }
            if (s[i] == '"') {
                auto value = detail::string(s, i);
                if (!value) {
                    return std::nullopt;
                }
                object[*key] = std::move(*value);
            } else {
                const size_t start = i;
                while (i < s.size() && detail::scalarChar(s[i])) {
                    ++i;
                }
                if (i == start) {
                    return std::nullopt;
                }
                if (auto scalar = s.substr(start, i - start); scalar != "null") {
                    object[*key] = std::string(scalar);
                }
            }
            detail::skipSpace(s, i);
            if (i < s.size() && s[i] == ',') {
                ++i;
                continue;
            }
            if (i < s.size() && s[i] == '}') {
                ++i;
                break;
            }
            return std::nullopt;
        }
    }
    detail::skipSpace(s, i);
    if (i != s.size()) {
        return std::nullopt;
    }
    return object;
}

inline std::string quote(std::string_view text) {
    std::string out = "\"";
    for (const char c : text) {
        const auto u = static_cast<unsigned char>(c);
        if (c == '"' || c == '\\') {
            out += '\\';
            out += c;
        } else if (u < 0x20) {
            static constexpr char hex[] = "0123456789abcdef";
            out += "\\u00";
            out += hex[u >> 4];
            out += hex[u & 0xf];
        } else {
            out += c;
        }
    }
    out += '"';
    return out;
}

} // namespace lingxi::json

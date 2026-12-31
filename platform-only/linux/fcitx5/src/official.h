// The release `lingxi-dict` installed under dict/ (platform-only/dictionaries defines the layout).
// Needs neither fcitx nor the core. Hashes were checked at installation; hashing 100 MB again on
// every start would delay the first key, so here only presence and size are checked.
#pragma once

#include <charconv>
#include <cstdint>
#include <filesystem>
#include <map>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

#include "auxiliary.h"
#include "json_line.h"

namespace lingxi {

struct OfficialRelease {
    std::string id;
    std::filesystem::path base;
    // Empty when the release has none.
    std::filesystem::path domain;
    std::filesystem::path english;
    std::filesystem::path emoji;
    std::vector<AuxiliaryTable> tables; // also those not downloaded, marked unavailable
};

namespace detail {

inline constexpr size_t ReleaseMaxBytes = 1024 * 1024;

struct Resource {
    std::string kind;
    std::filesystem::path path;
    std::string sha256;
    uintmax_t size = 0;
    std::vector<std::string> dependencies;

    bool present() const {
        std::error_code ec;
        return std::filesystem::is_regular_file(std::filesystem::symlink_status(path, ec)) &&
               std::filesystem::file_size(path, ec) == size && !ec;
    }
};

// One path component made of characters no release needs to escape.
inline bool isPlainName(std::string_view name) {
    for (const char c : name) {
        const bool plain = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                           (c >= '0' && c <= '9') || c == '.' || c == '-' || c == '_';
        if (!plain) {
            return false;
        }
    }
    return !name.empty() && name.front() != '.';
}

inline std::optional<json::Document> readDocument(const std::filesystem::path &path, size_t limit) {
    const auto text = readSmallFile(path, limit);
    return text ? json::parseDocument(*text) : std::nullopt;
}

inline std::optional<std::vector<std::string>> strings(const json::Document &document,
                                                       std::string_view name) {
    const auto list = member(document, name, json::Value::Kind::Nested);
    const auto items = list ? json::parseArray(*list) : std::nullopt;
    if (!items) {
        return std::nullopt;
    }
    std::vector<std::string> values;
    for (const auto &item : *items) {
        if (item.kind != json::Value::Kind::String) {
            return std::nullopt;
        }
        values.push_back(item.text);
    }
    return values;
}

inline std::optional<std::pair<std::string, Resource>>
readResource(const json::Value &value, const std::filesystem::path &root,
             const std::string &release) {
    using enum json::Value::Kind;
    const auto document =
        value.kind == Nested ? json::parseDocument(value.text) : std::nullopt;
    if (!document) {
        return std::nullopt;
    }
    const auto id = member(*document, "id", String);
    const auto kind = member(*document, "kind", String);
    const auto name = member(*document, "filename", String);
    const auto sha256 = member(*document, "sha256", String);
    const auto length = member(*document, "byte_length", Scalar);
    auto dependencies = strings(*document, "dependencies");
    if (!id || !kind || !name || !isPlainName(*name) || !sha256 || !length || !dependencies) {
        return std::nullopt;
    }
    Resource resource{std::string(*kind), {}, std::string(*sha256), 0, std::move(*dependencies)};
    const char *end = length->data() + length->size();
    const auto parsed = std::from_chars(length->data(), end, resource.size);
    if (parsed.ec != std::errc() || parsed.ptr != end) {
        return std::nullopt;
    }
    const char *category = nullptr;
    if (*kind == "base" || *kind == "english" || *kind == "emoji") {
        category = "base";
    } else if (*kind == "extension") {
        category = "extensions";
    } else if (*kind == "auxiliary") {
        category = "auxiliary";
    }
    resource.path =
        (category ? root / category / "official" : root / "releases") / release / *name;
    return std::pair{std::string(*id), std::move(resource)};
}

} // namespace detail

// The active release, or nothing when there is none or a required dictionary is missing.
inline std::optional<OfficialRelease> readOfficialRelease(const std::filesystem::path &root) {
    using enum json::Value::Kind;
    const auto state = detail::readDocument(root / "active.json", detail::ManifestMaxBytes);
    const auto active = state ? detail::member(*state, "active", String) : std::nullopt;
    if (!active || !detail::isPlainName(*active)) {
        return std::nullopt;
    }
    OfficialRelease release;
    release.id = *active;
    const auto manifest = detail::readDocument(root / "releases" / release.id / "manifest.json",
                                               detail::ReleaseMaxBytes);
    if (!manifest || detail::member(*manifest, "schema_version", Scalar) != "1" ||
        detail::member(*manifest, "release_id", String) != release.id) {
        return std::nullopt;
    }
    const auto defaults = detail::strings(*manifest, "default_resource_ids");
    const auto list = detail::member(*manifest, "resources", Nested);
    const auto items = list ? json::parseArray(*list) : std::nullopt;
    if (!defaults || !items) {
        return std::nullopt;
    }
    std::map<std::string, detail::Resource, std::less<>> resources;
    for (const auto &item : *items) {
        auto resource = detail::readResource(item, root, release.id);
        if (!resource) {
            return std::nullopt;
        }
        resources.insert(std::move(*resource));
    }
    for (const auto &id : *defaults) {
        const auto it = resources.find(id);
        if (it == resources.end() || !it->second.present()) {
            return std::nullopt;
        }
        if (it->second.kind == "base") {
            release.base = it->second.path;
        } else if (it->second.kind == "extension" && release.domain.empty()) {
            release.domain = it->second.path;
        }
    }
    if (release.base.empty()) {
        return std::nullopt;
    }
    for (const auto &[id, resource] : resources) {
        if (resource.kind == "english" && resource.present()) {
            release.english = resource.path;
        } else if (resource.kind == "emoji" && resource.present()) {
            release.emoji = resource.path;
        } else if (resource.kind == "auxiliary") {
            for (const auto &dependency : resource.dependencies) {
                const auto metadata = resources.find(dependency);
                if (metadata == resources.end() || metadata->second.kind != "metadata" ||
                    !metadata->second.present()) {
                    continue;
                }
                const auto document =
                    detail::readDocument(metadata->second.path, detail::ManifestMaxBytes);
                auto table = document ? detail::describeTable(*document, id, "bundled")
                                      : std::nullopt;
                if (!table || table->rule == AuxiliaryRule::None ||
                    detail::member(*document, "table_sha256", String) != resource.sha256 ||
                    detail::member(*document, "redistribution", String) != "bundled_audited") {
                    continue;
                }
                table->id = std::string(ReleasedTablePrefix) + id;
                table->path = resource.path;
                table->available = resource.present();
                release.tables.push_back(std::move(*table));
                break;
            }
        }
    }
    return release;
}

// Every table that can be selected: those of the active release, then those placed by hand.
inline std::vector<AuxiliaryTable> listAuxiliaryTables(const std::filesystem::path &dictionaries,
                                                       const std::filesystem::path &imported) {
    std::vector<AuxiliaryTable> tables;
    if (auto release = readOfficialRelease(dictionaries)) {
        tables = std::move(release->tables);
    }
    for (auto &table : scanAuxiliaryTables(imported)) {
        tables.push_back(std::move(table));
    }
    return tables;
}

} // namespace lingxi

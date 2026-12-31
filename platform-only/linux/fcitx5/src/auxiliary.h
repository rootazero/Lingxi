// Auxiliary code tables: those placed by hand under dict/auxiliary/imported/tables/<id>/, and
// the settings that select one of them or an official one (official.h). Needs neither fcitx nor the core, so the rules are unit-tested.
#pragma once

#include <algorithm>
#include <charconv>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <optional>
#include <string>
#include <string_view>
#include <system_error>
#include <utility>
#include <vector>

#include "json_line.h"

namespace lingxi {

// Mirrors the LX_AUXILIARY_RULE_* values; static_asserts in engine.cpp keep them equal.
enum class AuxiliaryRule : uint32_t { None = 0, FirstLast = 1, Stroke = 2 };

struct AuxiliaryTable {
    std::string id;
    std::string displayName;
    std::filesystem::path path; // table.tsv
    AuxiliaryRule rule = AuxiliaryRule::None;
    uint32_t usable = 0; // record_counts.usable; the core must load exactly this many
    bool available = true; // false for an official table that is not downloaded
};

// Official tables are selected as this plus their id, so none can be taken for an own one.
inline constexpr std::string_view ReleasedTablePrefix = "released-auxiliary-";
// Selected until the user chooses, as on the other platforms.
inline constexpr const char *DefaultTable = "released-auxiliary-builtin-strokes";

namespace detail {

inline constexpr size_t ManifestMaxBytes = 64 * 1024;

// ^[a-z0-9]+(-[a-z0-9]+)*$
inline bool isTableId(std::string_view id) {
    bool wordStarted = false;
    for (const char c : id) {
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {
            wordStarted = true;
        } else if (c == '-' && wordStarted) {
            wordStarted = false;
        } else {
            return false;
        }
    }
    return wordStarted;
}

// The name goes to D-Bus, which drops the connection on invalid UTF-8.
inline bool isDisplayText(std::string_view text) {
    for (size_t i = 0; i < text.size();) {
        const auto lead = static_cast<unsigned char>(text[i]);
        const size_t length = lead < 0x80             ? 1
                              : (lead >> 5) == 0x6    ? 2
                              : (lead >> 4) == 0xe    ? 3
                              : (lead >> 3) == 0x1e   ? 4
                                                      : 0;
        if (length == 0 || i + length > text.size() || lead < 0x20 || lead == 0x7f) {
            return false;
        }
        uint32_t code = length == 1 ? lead : lead & (0x7f >> length);
        for (size_t k = 1; k < length; ++k) {
            const auto next = static_cast<unsigned char>(text[i + k]);
            if ((next & 0xc0) != 0x80) {
                return false;
            }
            code = (code << 6) | (next & 0x3f);
        }
        constexpr uint32_t smallest[] = {0, 0, 0x80, 0x800, 0x10000};
        if (code < smallest[length] || code > 0x10ffff || (code >= 0xd800 && code < 0xe000)) {
            return false;
        }
        i += length;
    }
    return !text.empty();
}

// The member's text, or nothing when it is absent or of another kind.
inline std::optional<std::string_view> member(const json::Document &document, std::string_view name,
                                              json::Value::Kind kind) {
    const auto it = document.find(name);
    if (it == document.end() || it->second.kind != kind) {
        return std::nullopt;
    }
    return it->second.text;
}

inline std::optional<std::string> readSmallFile(const std::filesystem::path &path, size_t limit) {
    std::string text(limit + 1, '\0');
    std::ifstream input(path, std::ios::binary);
    input.read(text.data(), static_cast<std::streamsize>(text.size()));
    text.resize(static_cast<size_t>(input.gcount()));
    if (text.empty() || text.size() > limit) {
        return std::nullopt;
    }
    return text;
}

// What a table's manifest says about it; `path` is left for the caller.
inline std::optional<AuxiliaryTable> describeTable(const json::Document &manifest,
                                                   std::string_view id,
                                                   std::string_view sourceKind) {
    using enum json::Value::Kind;
    AuxiliaryTable table;
    table.id = id;
    if (member(manifest, "schema_version", Scalar) != "1" || member(manifest, "id", String) != id ||
        member(manifest, "format", String) != "lingxi-aux-tsv-v1" ||
        member(manifest, "source_kind", String) != sourceKind) {
        return std::nullopt;
    }
    const auto rule = member(manifest, "word_rule", String);
    if (rule == "none") {
        table.rule = AuxiliaryRule::None;
    } else if (rule == "first_last") {
        table.rule = AuxiliaryRule::FirstLast;
    } else if (rule == "stroke") {
        table.rule = AuxiliaryRule::Stroke;
    } else {
        return std::nullopt;
    }
    const auto name = member(manifest, "display_name", String);
    const auto counts = member(manifest, "record_counts", Nested);
    if (!name || !isDisplayText(*name) || !counts) {
        return std::nullopt;
    }
    table.displayName = *name;
    const auto stats = json::parseDocument(*counts);
    const auto usable = stats ? member(*stats, "usable", Scalar) : std::nullopt;
    if (!usable) {
        return std::nullopt;
    }
    const char *end = usable->data() + usable->size();
    const auto parsed = std::from_chars(usable->data(), end, table.usable);
    if (parsed.ec != std::errc() || parsed.ptr != end) {
        return std::nullopt;
    }
    return table;
}

inline std::optional<AuxiliaryTable> readTable(const std::filesystem::path &directory) {
    namespace fs = std::filesystem;
    const std::string id = directory.filename().string();
    const fs::path tablePath = directory / "table.tsv";
    const fs::path manifestPath = directory / "manifest.json";
    std::error_code ec;
    // symlink_status: a link in any of the three places disqualifies the table.
    if (!isTableId(id) || id.starts_with(ReleasedTablePrefix) ||
        !fs::is_directory(fs::symlink_status(directory, ec)) ||
        !fs::is_regular_file(fs::symlink_status(manifestPath, ec)) ||
        !fs::is_regular_file(fs::symlink_status(tablePath, ec))) {
        return std::nullopt;
    }
    const auto text = readSmallFile(manifestPath, ManifestMaxBytes);
    const auto manifest = text ? json::parseDocument(*text) : std::nullopt;
    auto table = manifest ? describeTable(*manifest, id, "user_import") : std::nullopt;
    if (table) {
        table->path = tablePath;
    }
    return table;
}

} // namespace detail

// The valid tables under `root`, sorted by id. An invalid one is left out; a missing or
// unreadable directory has none.
inline std::vector<AuxiliaryTable> scanAuxiliaryTables(const std::filesystem::path &root) {
    std::vector<AuxiliaryTable> tables;
    std::error_code ec;
    for (std::filesystem::directory_iterator it(root, ec), end; !ec && it != end;
         it.increment(ec)) {
        if (auto table = detail::readTable(it->path())) {
            tables.push_back(std::move(*table));
        }
    }
    std::ranges::sort(tables, {}, &AuxiliaryTable::id);
    return tables;
}

// The trigger is one ASCII punctuation mark other than the pinyin separator `'`.
inline std::optional<uint8_t> auxiliaryTriggerByte(std::string_view text) {
    if (text.size() != 1) {
        return std::nullopt;
    }
    const char c = text.front();
    const bool alphanumeric =
        (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9');
    if (c <= ' ' || c > '~' || alphanumeric || c == '\'') {
        return std::nullopt;
    }
    return static_cast<uint8_t>(c);
}

// (saved value, shown name) pairs for the table drop-down. A selected table that is not
// available stays listed, so saving the other settings cannot drop the choice.
using AuxiliaryChoices = std::vector<std::pair<std::string, std::string>>;

inline AuxiliaryChoices auxiliaryChoices(const std::vector<AuxiliaryTable> &tables,
                                         std::string_view selected) {
    AuxiliaryChoices choices{{"", "未选择"}};
    bool listed = selected.empty();
    for (const auto &table : tables) {
        choices.emplace_back(table.id,
                             table.displayName + (table.available ? "" : "（未下载）"));
        listed = listed || table.id == selected;
    }
    if (!listed) {
        choices.emplace_back(selected, std::string(selected) + "（缺失）");
    }
    return choices;
}

// What the settings ask of the core. `problem` says why auxiliary codes will not work; it is
// shown to the user and therefore never contains a local path.
struct AuxiliaryPlan {
    bool enabled = false;
    uint8_t trigger = 0;
    std::optional<AuxiliaryTable> table;
    std::string problem;
};

inline AuxiliaryPlan planAuxiliary(bool enabled, std::string_view trigger,
                                   std::string_view tableId,
                                   std::vector<AuxiliaryTable> tables) {
    AuxiliaryPlan plan;
    if (!enabled) {
        return plan;
    }
    const auto byte = auxiliaryTriggerByte(trigger);
    if (!byte) {
        plan.problem = "触发键须是一个 ASCII 标点，且不能是 '";
        return plan;
    }
    plan.enabled = true;
    plan.trigger = *byte;
    if (tableId.empty()) {
        plan.problem = "未选择码表";
        return plan;
    }
    for (auto &table : tables) {
        if (table.id == tableId && !table.available) {
            plan.problem = "码表“" + table.displayName + "”尚未下载，请运行 lingxi-dict install " +
                           table.id.substr(ReleasedTablePrefix.size());
            return plan;
        }
        if (table.id == tableId) {
            plan.table = std::move(table);
            return plan;
        }
    }
    // Only a well-formed id is repeated back: anything else may be a path typed by hand.
    plan.problem = detail::isTableId(tableId)
                       ? "码表“" + std::string(tableId) + "”缺失或已损坏"
                       : std::string("选中的码表缺失或已损坏");
    return plan;
}

} // namespace lingxi

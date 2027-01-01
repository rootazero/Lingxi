// Host logic that needs neither fcitx nor the core: key mapping, voice protocol, paths.
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <map>
#include <string>

#include <unistd.h>

#include "auxiliary.h"
#include "config_apply.h"
#include "json_line.h"
#include "keymap.h"
#include "official.h"
#include "paths.h"

namespace {

int failures = 0;

#define CHECK(cond)                                                                            \
    do {                                                                                       \
        if (!(cond)) {                                                                         \
            std::fprintf(stderr, "%s:%d: CHECK(%s) failed\n", __FILE__, __LINE__, #cond);      \
            ++failures;                                                                        \
        }                                                                                      \
    } while (0)

using namespace lingxi;

constexpr Composition idle{};
constexpr Composition composing{true, 8, 3};

KeyPress key(uint32_t s) { return {s}; }

void selectionIdentity() {
    using enum EngineEvent;
    Composition page{true, 8, 3};
    page.publication = 2;
    const auto first = decide(key('1'), page);
    CHECK(first.arg0 == 8 && page.acceptsCandidate(2, first.arg0));
    CHECK(!page.acceptsCandidate(1, first.arg0));
    CHECK(!page.acceptsCandidate(2, 7));
    CHECK(!page.acceptsCandidate(2, 11));
    CHECK(page.explicitSelection(first.event));
    CHECK(!page.explicitSelection(MovePage));
    CHECK(!page.explicitSelection(Space));
    page.navigated = true;
    CHECK(page.explicitSelection(Space));
    CHECK(!page.explicitSelection(Enter));
    CHECK(!idle.acceptsCandidate(0, 0));
}

void keymap() {
    using enum EngineEvent;
    // Composition only starts on plain lowercase letters.
    CHECK(decide(key('n'), idle).action == KeyAction::Engine);
    CHECK(decide(key('n'), idle).event == Char && decide(key('n'), idle).arg0 == 'n');
    CHECK(decide({'N', true}, idle).action == KeyAction::Pass);
    for (uint32_t s : {uint32_t{'1'}, uint32_t{' '}, uint32_t{','}, sym::Return, sym::BackSpace,
                       sym::Escape, sym::Left}) {
        CHECK(decide(key(s), idle).action == KeyAction::Pass);
    }
    // Shortcuts always reach the application.
    CHECK(decide({'c', false, true}, composing).action == KeyAction::Pass);
    CHECK(decide({'v', false, false, true}, idle).action == KeyAction::Pass);
    CHECK(decide({'a', false, false, false, true}, composing).action == KeyAction::Pass);

    // Digits select within the visible window by absolute index.
    CHECK(decide(key('1'), composing).event == Select && decide(key('1'), composing).arg0 == 8);
    CHECK(decide(key('3'), composing).arg0 == 10);
    CHECK(decide(key('4'), composing).action == KeyAction::Consume);
    CHECK(decide(key('9'), composing).action == KeyAction::Consume);

    CHECK(decide(key(sym::Space), composing).event == Space);
    CHECK(decide(key(sym::Return), composing).event == Enter);
    CHECK(decide(key(sym::KpEnter), composing).event == Enter);
    CHECK(decide(key(sym::BackSpace), composing).event == Backspace);
    CHECK(decide(key(sym::Escape), composing).event == Escape);
    CHECK(decide(key('\''), composing).event == Char);
    CHECK(decide({'A', true}, composing).event == Char);

    const auto delta = [](KeyPress k) { return decide(k, composing).delta; };
    CHECK(decide(key(sym::Left), composing).event == MoveSelection && delta(key(sym::Left)) == -1);
    CHECK(delta(key(sym::Right)) == 1);
    CHECK(delta(key(sym::Tab)) == 1);
    CHECK(delta({sym::Tab, true}) == -1);
    CHECK(delta(key(sym::IsoLeftTab)) == -1);
    CHECK(decide(key(sym::PageDown), composing).event == MovePage && delta(key(sym::PageDown)) == 1);
    CHECK(delta(key(sym::Up)) == -1 && delta(key('-')) == -1);
    CHECK(delta(key(sym::Down)) == 1 && delta(key('=')) == 1);

    // Punctuation confirms first; unknown function keys never leak mid-composition.
    CHECK(decide(key(','), composing).action == KeyAction::CommitThenPass);
    CHECK(decide(key('.'), composing).action == KeyAction::CommitThenPass);
    CHECK(decide(key(0xffff), composing).action == KeyAction::Consume); // Delete
    CHECK(decide(key(0xffbe), composing).action == KeyAction::Consume); // F1
}

void auxiliaryKeys() {
    using enum EngineEvent;
    constexpr Composition aux{true, 0, 3, ';'};
    // The trigger enters the auxiliary segment instead of confirming the highlighted candidate.
    CHECK(decide(key(';'), aux).action == KeyAction::Engine);
    CHECK(decide(key(';'), aux).event == Char && decide(key(';'), aux).arg0 == ';');
    CHECK(decide(key(';'), composing).action == KeyAction::CommitThenPass);
    CHECK(decide(key(','), aux).action == KeyAction::CommitThenPass);
    // Without a composition, and with a modifier, the application gets the trigger.
    CHECK(decide(key(';'), Composition{false, 0, 0, ';'}).action == KeyAction::Pass);
    CHECK(decide({';', false, true}, aux).action == KeyAction::Pass);
    // `-` and `=` turn pages unless one of them is the trigger.
    constexpr Composition dash{true, 0, 3, '-'};
    constexpr Composition equals{true, 0, 3, '='};
    CHECK(decide(key('-'), dash).event == Char && decide(key('-'), dash).arg0 == '-');
    CHECK(decide(key('='), dash).event == MovePage);
    CHECK(decide(key('='), equals).event == Char && decide(key('='), equals).arg0 == '=');
    CHECK(decide(key('-'), equals).event == MovePage);
    CHECK(decide({':', true}, Composition{true, 0, 3, ':'}).event == Char);
    // An empty filtered list still routes editing keys to the core and swallows digits.
    constexpr Composition empty{true, 0, 0, ';'};
    CHECK(decide(key('1'), empty).action == KeyAction::Consume);
    CHECK(decide(key(sym::Space), empty).event == Space);
    CHECK(decide(key(sym::Escape), empty).event == Escape);
    CHECK(decide(key(sym::BackSpace), empty).event == Backspace);

    // Only keys without a meaning inside the open segment close it.
    constexpr Composition open{true, 0, 3, ';', true};
    for (uint32_t s : {',', '0', 'A', 'Z', '\''}) {
        CHECK(leavesAuxiliary(key(s), open));
        CHECK(!leavesAuxiliary(key(s), aux));
    }
    for (uint32_t s : {uint32_t{'a'}, uint32_t{'1'}, uint32_t{'9'}, uint32_t{';'}, uint32_t{'-'},
                       sym::Space, sym::Return, sym::BackSpace, sym::Escape, sym::Tab}) {
        CHECK(!leavesAuxiliary(key(s), open));
        // As part of a shortcut every key closes it; the application still gets the shortcut.
        for (const KeyPress &shortcut : {KeyPress{s, false, true}, KeyPress{s, false, false, true},
                                         KeyPress{s, false, false, false, true}}) {
            CHECK(leavesAuxiliary(shortcut, open));
            CHECK(!leavesAuxiliary(shortcut, aux));
            CHECK(decide(shortcut, open).action == KeyAction::Pass);
        }
    }
    // Pressing only modifiers (Shift_L, Control_L, Super_R, ISO_Level3_Shift) is no shortcut yet.
    for (uint32_t s : {0xffe1u, 0xffe3u, 0xffecu, 0xfe03u}) {
        CHECK(!leavesAuxiliary(key(s), open));
        CHECK(!leavesAuxiliary({s, false, true}, open));
    }
}

struct TempDir {
    std::filesystem::path path;
    TempDir() {
        std::string pattern = (std::filesystem::temp_directory_path() / "lx-aux-XXXXXX").string();
        if (!mkdtemp(pattern.data())) {
            std::abort();
        }
        path = pattern;
    }
    ~TempDir() {
        std::error_code ec;
        std::filesystem::remove_all(path, ec);
    }
};

void writeFile(const std::filesystem::path &path, const std::string &text) {
    std::ofstream(path, std::ios::binary) << text;
}

std::string manifest(const std::string &id, const std::string &rule = "none",
                     const std::string &schema = "1",
                     const std::string &format = "lingxi-aux-tsv-v1",
                     const std::string &source = "user_import",
                     const std::string &counts = R"({"read":2,"usable":2,"skipped":0})") {
    return "{\"schema_version\":" + schema + ",\"id\":\"" + id + "\",\"display_name\":\"表 " + id +
           "\",\"format\":\"" + format + "\",\"word_rule\":\"" + rule +
           "\",\"table_sha256\":\"x\",\"source_kind\":\"" + source +
           "\",\"record_counts\":" + counts + "}";
}

std::filesystem::path writeTable(const std::filesystem::path &root, const std::string &dir,
                                 const std::string &metadata) {
    const auto table = root / dir;
    std::filesystem::create_directories(table);
    writeFile(table / "manifest.json", metadata);
    writeFile(table / "table.tsv", "\xe5\x8f\xb7\tqx\n");
    return table;
}

std::string ids(const std::vector<AuxiliaryTable> &tables) {
    std::string joined;
    for (const auto &table : tables) {
        joined += table.id + " ";
    }
    return joined;
}

void auxiliaryScan() {
    namespace fs = std::filesystem;
    TempDir temp;
    const auto root = temp.path / "tables";
    CHECK(scanAuxiliaryTables(root).empty()); // no directory yet
    fs::create_directories(root);
    writeFile(temp.path / "plain", "x");
    CHECK(scanAuxiliaryTables(temp.path / "plain").empty());

    writeTable(root, "zeta", manifest("zeta", "stroke"));
    writeTable(root, "alpha-2", manifest("alpha-2", "first_last"));
    writeTable(root, "mid", manifest("mid"));
    auto tables = scanAuxiliaryTables(root);
    CHECK(ids(tables) == "alpha-2 mid zeta ");
    if (tables.size() == 3) {
        CHECK(tables[0].rule == AuxiliaryRule::FirstLast);
        CHECK(tables[1].rule == AuxiliaryRule::None);
        CHECK(tables[2].rule == AuxiliaryRule::Stroke);
        CHECK(tables[0].displayName == "表 alpha-2");
        CHECK(tables[0].path == root / "alpha-2" / "table.tsv");
        CHECK(tables[0].usable == 2);
    }

    // Each of these is skipped without hiding the valid ones.
    writeTable(root, "renamed", manifest("other"));
    for (const char *bad : {"Upper", "-lead", "trail-", "two--dash", "under_score"}) {
        writeTable(root, bad, manifest(bad));
    }
    writeTable(root, "rule", manifest("rule", "pinyin"));
    writeTable(root, "schema", manifest("schema", "none", "2"));
    writeTable(root, "schema-text", manifest("schema-text", "none", "\"1\""));
    writeTable(root, "format", manifest("format", "none", "1", "lingxi-aux-tsv-v2"));
    writeTable(root, "source", manifest("source", "none", "1", "lingxi-aux-tsv-v1", "bundled"));
    writeTable(root, "counts", manifest("counts", "none", "1", "lingxi-aux-tsv-v1", "user_import",
                                        R"({"usable":"2"})"));
    writeTable(root, "no-counts", manifest("no-counts", "none", "1", "lingxi-aux-tsv-v1",
                                           "user_import", "2"));
    writeTable(root, "broken", "{\"id\":\"broken\",");
    writeTable(root, "bad-utf8", [] {
        std::string text = manifest("bad-utf8");
        text.insert(text.find("表"), "\xff");
        return text;
    }());
    writeTable(root, "huge", manifest("huge") + std::string(64 * 1024, ' '));
    fs::remove(writeTable(root, "no-manifest", manifest("no-manifest")) / "manifest.json");
    fs::remove(writeTable(root, "no-table", manifest("no-table")) / "table.tsv");
    const auto directory = writeTable(root, "table-dir", manifest("table-dir")) / "table.tsv";
    fs::remove(directory);
    fs::create_directory(directory);
    writeFile(root / "stray-file", "x");

    // Symlinks in any of the three places.
    writeTable(temp.path / "outside", "linked-dir", manifest("linked-dir"));
    fs::create_directory_symlink(temp.path / "outside" / "linked-dir", root / "linked-dir");
    for (const auto *name : {"manifest.json", "table.tsv"}) {
        const std::string id = std::string("linked-") + (name[0] == 'm' ? "manifest" : "table");
        const auto file = writeTable(root, id, manifest(id)) / name;
        fs::rename(file, temp.path / id);
        fs::create_symlink(temp.path / id, file);
    }
    CHECK(ids(scanAuxiliaryTables(root)) == "alpha-2 mid zeta ");
}

void auxiliarySettings() {
    for (const char *good : {";", "`", "-", "=", ",", "\""}) {
        CHECK(auxiliaryTriggerByte(good) == static_cast<uint8_t>(good[0]));
    }
    for (const char *bad : {"", ";;", "'", "a", "Z", "1", " ", "\t", "；"}) {
        CHECK(!auxiliaryTriggerByte(bad).has_value());
    }

    const std::vector<AuxiliaryTable> tables{{"a", "甲", {}, AuxiliaryRule::None, 1}};
    CHECK((auxiliaryChoices(tables, "a") == AuxiliaryChoices{{"", "未选择"}, {"a", "甲"}}));
    CHECK((auxiliaryChoices(tables, "") == AuxiliaryChoices{{"", "未选择"}, {"a", "甲"}}));
    CHECK((auxiliaryChoices(tables, "gone") ==
           AuxiliaryChoices{{"", "未选择"}, {"a", "甲"}, {"gone", "gone（缺失）"}}));

    TempDir temp;
    writeTable(temp.path, "mine", manifest("mine"));
    const auto off = planAuxiliary(false, "bad", "gone", scanAuxiliaryTables(temp.path));
    CHECK(!off.enabled && !off.table && off.problem.empty());
    const auto on = planAuxiliary(true, ";", "mine", scanAuxiliaryTables(temp.path));
    CHECK(on.enabled && on.trigger == ';' && on.table && on.table->id == "mine");
    CHECK(on.problem.empty());
    const auto trigger = planAuxiliary(true, "a", "mine", scanAuxiliaryTables(temp.path));
    CHECK(!trigger.enabled && !trigger.table && trigger.problem.find("触发键") != std::string::npos);
    const auto missing = planAuxiliary(true, ";", "gone", scanAuxiliaryTables(temp.path));
    CHECK(missing.enabled && !missing.table && missing.problem.find("gone") != std::string::npos);
    const auto unselected = planAuxiliary(true, ";", "", scanAuxiliaryTables(temp.path));
    CHECK(unselected.enabled && !unselected.table && !unselected.problem.empty());
    // A hand-written value that is not an id is never echoed, so no local path reaches the panel.
    const auto path = planAuxiliary(true, ";", temp.path.string(), scanAuxiliaryTables(temp.path));
    CHECK(!path.table && !path.problem.empty() && path.problem.find('/') == std::string::npos);

    // An own table cannot take the id of an official one.
    const std::string taken = std::string(ReleasedTablePrefix) + "moqi";
    writeTable(temp.path, taken, manifest(taken));
    CHECK(ids(scanAuxiliaryTables(temp.path)) == "mine ");
    const std::vector<AuxiliaryTable> absent{{taken, "墨奇", {}, AuxiliaryRule::FirstLast, 1, false}};
    CHECK(auxiliaryChoices(absent, taken).back().second == "墨奇（未下载）");
    const auto undownloaded = planAuxiliary(true, ";", taken, absent);
    CHECK(undownloaded.enabled && !undownloaded.table);
    CHECK(undownloaded.problem.ends_with("lingxi-dict install moqi"));
}

// A release as lingxi-dict lays it out. Every file holds "data" except the table metadata.
struct ReleaseTree {
    TempDir temp;
    std::string resources;
    std::string defaults = R"(["official-base","official-domain"])";

    std::filesystem::path file(const std::string &category, const std::string &name) const {
        return temp.path / (category.empty() ? "releases/r1" : category + "/official/r1") / name;
    }
    void add(const std::string &id, const std::string &kind, const std::string &category,
             const std::string &name, const std::string &dependencies = "[]",
             const std::string &content = "data") {
        std::filesystem::create_directories(file(category, name).parent_path());
        writeFile(file(category, name), content);
        resources += std::string(resources.empty() ? "" : ",") + R"({"id":")" + id +
                     R"(","kind":")" + kind + R"(","filename":")" + name +
                     R"(","sha256":"x","byte_length":)" + std::to_string(content.size()) +
                     R"(,"dependencies":)" + dependencies + "}";
    }
    void addTable(const std::string &id, const std::string &metadata) {
        add(id, "auxiliary", "auxiliary", id + ".tsv",
            R"([")" + id + R"(-notice",")" + id + R"(-metadata"])");
        add(id + "-notice", "license", "", id + ".txt");
        add(id + "-metadata", "metadata", "", id + ".json", "[]", metadata);
    }
    std::optional<OfficialRelease> read(const std::string &active = "r1") const {
        std::filesystem::create_directories(file("", "x").parent_path());
        writeFile(temp.path / "active.json", R"({"active":")" + active + R"(","blocked":[]})");
        writeFile(file("", "manifest.json"),
                  R"({"schema_version":1,"release_id":"r1","default_resource_ids":)" + defaults +
                      R"(,"resources":[)" + resources + "]}");
        return readOfficialRelease(temp.path);
    }
};

std::string audited(const std::string &id, const std::string &rule = "first_last") {
    std::string text = manifest(id, rule, "1", "lingxi-aux-tsv-v1", "bundled");
    text.insert(text.size() - 1, R"(,"redistribution":"bundled_audited")");
    return text;
}

void official() {
    CHECK(!readOfficialRelease("/nonexistent").has_value());

    ReleaseTree tree;
    tree.add("official-base", "base", "base", "base.lx");
    tree.add("official-domain", "extension", "extensions", "domain.lx");
    tree.add("extra", "extension", "extensions", "extra.lx");
    tree.add("official-english", "english", "base", "english-words.tsv");
    tree.add("official-emoji", "emoji", "base", "emoji-annotations.tsv");
    tree.addTable("moqi", audited("moqi"));
    tree.addTable("builtin-strokes", audited("builtin-strokes", "stroke"));
    // Not offered: no word rule, another table's hash, not audited.
    tree.addTable("no-rule", audited("no-rule", "none"));
    std::string other = audited("other-hash");
    other.replace(other.find(R"("table_sha256":"x")"), 18, R"("table_sha256":"y")");
    tree.addTable("other-hash", other);
    tree.addTable("unaudited", manifest("unaudited", "stroke", "1", "lingxi-aux-tsv-v1", "bundled"));

    const auto release = tree.read();
    CHECK(release.has_value());
    if (release) {
        CHECK(release->base == tree.file("base", "base.lx"));
        CHECK(release->domain == tree.file("extensions", "domain.lx"));
        CHECK(release->english == tree.file("base", "english-words.tsv"));
        CHECK(release->emoji == tree.file("base", "emoji-annotations.tsv"));
        CHECK(ids(release->tables) ==
              "released-auxiliary-builtin-strokes released-auxiliary-moqi ");
        CHECK(release->tables.front().id == DefaultTable && release->tables.front().available);
        CHECK(release->tables.front().rule == AuxiliaryRule::Stroke);
    }
    // Official tables come before own ones.
    writeTable(tree.temp.path / "imported", "mine", manifest("mine"));
    CHECK(ids(listAuxiliaryTables(tree.temp.path, tree.temp.path / "imported")) ==
          "released-auxiliary-builtin-strokes released-auxiliary-moqi mine ");

    CHECK(!tree.read("r2").has_value());
    CHECK(!tree.read("../r1").has_value());
    CHECK(!tree.read("").has_value());

    // Damaged or missing optional files only switch themselves off.
    writeFile(tree.file("auxiliary", "moqi.tsv"), "cut");
    std::filesystem::remove(tree.file("base", "emoji-annotations.tsv"));
    const auto partial = tree.read();
    CHECK(partial && partial->emoji.empty() && partial->tables.size() == 2 &&
          !partial->tables.back().available);

    // A required one does not leave half a release.
    std::filesystem::remove(tree.file("extensions", "domain.lx"));
    CHECK(!tree.read().has_value());

    ReleaseTree escaping;
    escaping.add("official-base", "base", "base", "base.lx");
    escaping.defaults = R"(["official-base"])";
    CHECK(escaping.read().has_value());
    escaping.resources.replace(escaping.resources.find("base.lx"), 7, "../base.lx");
    CHECK(!escaping.read().has_value());
}

void metadata() {
    using Kind = json::Value::Kind;
    const auto parsed = json::parseDocument(
        R"( {"s":"1","n":1,"b":true,"z":null,"o":{"usable":3,"a":[{"b":"}"}]},"l":[1,2]} )");
    CHECK(parsed.has_value());
    if (parsed) {
        CHECK(parsed->at("s").kind == Kind::String && parsed->at("s").text == "1");
        CHECK(parsed->at("n").kind == Kind::Scalar && parsed->at("n").text == "1");
        CHECK(parsed->at("o").kind == Kind::Nested && parsed->at("l").kind == Kind::Nested);
        CHECK(!parsed->contains("z"));
        const auto inner = json::parseDocument(parsed->at("o").text);
        CHECK(inner && inner->at("usable").text == "3");
    }
    for (const char *bad : {"", "[]", "{", R"({"a":tru})", R"({"a":{"b":1})", R"({"a":{"b"}})",
                            R"({"a":[1,]})", R"({"a":{]}})", R"({"a":1} x)", R"({"a":01x})"}) {
        CHECK(!json::parseDocument(bad).has_value());
    }
    const auto items = json::parseArray(R"([ "a" , {"b":[1]},2 ])");
    CHECK(items && items->size() == 3 && items->at(0).text == "a" &&
          items->at(1).text == R"({"b":[1]})" && items->at(2).kind == Kind::Scalar);
    CHECK(json::parseArray("[]") && json::parseArray("[]")->empty());
    for (const char *bad : {"", "{}", "1", "[", "[1,]", "[1] x", "[,]"}) {
        CHECK(!json::parseArray(bad).has_value());
    }
    const auto nest = [](int depth) {
        return "{\"a\":" + std::string(depth, '[') + std::string(depth, ']') + "}";
    };
    CHECK(json::parseDocument(nest(4)).has_value());
    CHECK(!json::parseDocument(nest(64)).has_value());
    CHECK(!json::parseDocument(nest(60000)).has_value());
}

void protocol() {
    auto e = json::parse(
        R"({"event":"final","session":3,"text":"我用 Rust 写了\"输入法\"\n","audio_ms":4000})");
    CHECK(e.has_value());
    CHECK(e->at("event") == "final");
    CHECK(e->at("session") == "3");
    CHECK(e->at("text") == "我用 Rust 写了\"输入法\"\n");
    CHECK(e->at("audio_ms") == "4000");

    auto failed = json::parse(R"({"event":"failed","session":null,"stage":"session","code":"busy"})");
    CHECK(failed && !failed->contains("session") && failed->at("code") == "busy");

    auto escaped = json::parse(R"( { "t" : "\u7075\u7280 \ud83d\ude00 \/" } )");
    CHECK(escaped && escaped->at("t") == "灵犀 😀 /");
    CHECK(json::parse("{}").has_value());

    for (const char *bad : {"", "[]", "{", R"({"a":})", R"({"a":1,})", R"({"a":"x"} x)",
                            R"({"a":{"b":1}})", R"({"a":[1]})", R"({"a":"\ud83d"})",
                            R"({"a":"\udc00"})", R"({"a":"\x"})", "{\"a\":\"\x01\"}",
                            R"({"a":"unterminated)"}) {
        CHECK(!json::parse(bad).has_value());
    }

    CHECK(json::quote("a\"b\\c\n") == R"("a\"b\\c\u000a")");
    CHECK(json::quote("灵犀") == "\"灵犀\"");
    auto round = json::parse("{\"k\":" + json::quote("x\"\t\\y") + "}");
    CHECK(round && round->at("k") == "x\"\t\\y");
}

void locations() {
    auto from = [](std::map<std::string, std::string> vars) {
        return resolvePaths([vars](const char *name) -> std::optional<std::string> {
            auto it = vars.find(name);
            return it == vars.end() ? std::nullopt : std::optional(it->second);
        });
    };
    auto home = from({{"HOME", "/home/u"}});
    CHECK(home && home->root == "/home/u/.config/lingxi");
    CHECK(home->base == "/home/u/.config/lingxi/dict/base/base.lx");
    CHECK(home->domain == "/home/u/.config/lingxi/dict/extensions/domain.lx");
    CHECK(home->learning == "/home/u/.config/lingxi/learning");
    CHECK(home->auxiliaryTables == "/home/u/.config/lingxi/dict/auxiliary/imported/tables");

    auto xdg = from({{"HOME", "/home/u"}, {"XDG_CONFIG_HOME", "/cfg"}});
    CHECK(xdg && xdg->root == "/cfg/lingxi");
    // Relative values are ignored, as the XDG spec requires.
    auto relative = from({{"HOME", "/home/u"}, {"XDG_CONFIG_HOME", "cfg"}});
    CHECK(relative && relative->root == "/home/u/.config/lingxi");
    auto dict = from({{"HOME", "/home/u"}, {"LINGXI_DICT", "/opt/base.lx"}});
    CHECK(home->dictionaries == "/home/u/.config/lingxi/dict" && !home->overridden);
    CHECK(dict && dict->overridden && dict->base == "/opt/base.lx" && dict->learning == "/home/u/.config/lingxi/learning");
    CHECK(!from({{"LINGXI_DICT", "rel.lx"}, {"HOME", "/h"}})->base.starts_with("rel"));
    CHECK(!from({}).has_value());
    CHECK(!from({{"HOME", "relative"}}).has_value());
}

void configApply() {
    CHECK(validEnabledValue("True"));
    CHECK(validEnabledValue("False"));
    CHECK(!validEnabledValue(""));
    CHECK(!validEnabledValue("not-a-bool"));

    const std::string candidate = "new";
    std::string active = "current";
    std::string disk = "externally changed";
    int applied = 0;
    auto publish = [&](const std::string &next) {
        CHECK(next == disk);
        active = next;
        ++applied;
    };
    CHECK(!saveConfig(candidate, [](const auto &) { return false; }, publish));
    CHECK(active == "current");
    CHECK(disk == "externally changed");
    CHECK(applied == 0);
    CHECK(saveConfig(candidate, [&](const auto &next) {
        CHECK(active == "current");
        disk = next;
        return true;
    }, publish));
    CHECK(active == candidate);
    CHECK(applied == 1);
}

} // namespace

int main() {
    keymap();
    selectionIdentity();
    auxiliaryKeys();
    auxiliaryScan();
    auxiliarySettings();
    official();
    metadata();
    protocol();
    locations();
    configApply();
    if (failures) {
        std::fprintf(stderr, "%d check(s) failed\n", failures);
        return EXIT_FAILURE;
    }
    std::puts("all host logic checks passed");
}

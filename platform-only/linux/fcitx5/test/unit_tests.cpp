// Host logic that needs neither fcitx nor the core: key mapping, voice protocol, paths.
#include <cstdio>
#include <cstdlib>
#include <map>
#include <string>

#include "json_line.h"
#include "keymap.h"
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

    auto xdg = from({{"HOME", "/home/u"}, {"XDG_CONFIG_HOME", "/cfg"}});
    CHECK(xdg && xdg->root == "/cfg/lingxi");
    // Relative values are ignored, as the XDG spec requires.
    auto relative = from({{"HOME", "/home/u"}, {"XDG_CONFIG_HOME", "cfg"}});
    CHECK(relative && relative->root == "/home/u/.config/lingxi");
    auto dict = from({{"HOME", "/home/u"}, {"LINGXI_DICT", "/opt/base.lx"}});
    CHECK(dict && dict->base == "/opt/base.lx" && dict->learning == "/home/u/.config/lingxi/learning");
    CHECK(!from({{"LINGXI_DICT", "rel.lx"}, {"HOME", "/h"}})->base.starts_with("rel"));
    CHECK(!from({}).has_value());
    CHECK(!from({{"HOME", "relative"}}).has_value());
}

} // namespace

int main() {
    keymap();
    protocol();
    locations();
    if (failures) {
        std::fprintf(stderr, "%d check(s) failed\n", failures);
        return EXIT_FAILURE;
    }
    std::puts("all host logic checks passed");
}

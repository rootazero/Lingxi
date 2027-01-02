// Maps a key press to what the engine should do with it. Pure: no fcitx or core types, so the
// rules are unit-tested directly.
#pragma once

#include <cstdint>

namespace lingxi {

// X11 keysym values; printable ASCII keysyms equal their code point.
namespace sym {
inline constexpr uint32_t Space = 0x20;
inline constexpr uint32_t BackSpace = 0xff08;
inline constexpr uint32_t Tab = 0xff09;
inline constexpr uint32_t Return = 0xff0d;
inline constexpr uint32_t Escape = 0xff1b;
inline constexpr uint32_t Left = 0xff51;
inline constexpr uint32_t Up = 0xff52;
inline constexpr uint32_t Right = 0xff53;
inline constexpr uint32_t Down = 0xff54;
inline constexpr uint32_t PageUp = 0xff55;
inline constexpr uint32_t PageDown = 0xff56;
inline constexpr uint32_t KpEnter = 0xff8d;
inline constexpr uint32_t IsoLeftTab = 0xfe20;
} // namespace sym

// Mirrors the LX_EV_* values in lingxi_track_a.h; static_asserts in engine.cpp keep them equal.
enum class EngineEvent : uint32_t {
    Char = 1,
    Backspace = 2,
    Space = 3,
    Enter = 4,
    Select = 5,
    MoveSelection = 6,
    MovePage = 7,
    Escape = 8,
};

struct KeyPress {
    uint32_t sym = 0;
    bool shift = false;
    bool ctrl = false;
    bool alt = false;
    bool super = false;
};

struct Composition {
    bool active = false;
    uint32_t windowStart = 0;
    uint32_t candidateCount = 0;
    // Key that enters the auxiliary code segment; 0 when auxiliary codes are unavailable.
    uint32_t auxiliaryTrigger = 0;
    // The auxiliary code segment is open.
    bool inAuxiliary = false;
    uint64_t publication = 0;
    bool navigated = false;

    constexpr bool acceptsCandidate(uint64_t origin, uint32_t index) const {
        return active && publication == origin && index >= windowStart &&
               index - windowStart < candidateCount;
    }

    constexpr bool explicitSelection(EngineEvent event) const {
        return event == EngineEvent::Select || (event == EngineEvent::Space && navigated);
    }
};

enum class KeyAction {
    Pass,           // the application gets the key
    Consume,        // swallowed so it cannot disturb the composition
    Engine,         // forward `event`
    CommitThenPass, // confirm the highlighted candidate, then let the key through
};

struct KeyDecision {
    KeyAction action = KeyAction::Pass;
    EngineEvent event = EngineEvent::Char;
    uint64_t arg0 = 0;
    int16_t delta = 0;

    static constexpr KeyDecision engine(EngineEvent e, uint64_t arg0 = 0, int16_t delta = 0) {
        return {KeyAction::Engine, e, arg0, delta};
    }
};

constexpr bool isLower(uint32_t s) { return s >= 'a' && s <= 'z'; }
constexpr bool isUpper(uint32_t s) { return s >= 'A' && s <= 'Z'; }
constexpr bool isPrintable(uint32_t s) { return s >= 0x20 && s <= 0x7e; }

constexpr KeyDecision decide(const KeyPress &key, const Composition &composition) {
    using enum EngineEvent;
    if (key.ctrl || key.alt || key.super) {
        return {};
    }
    if (!composition.active) {
        // Composition starts only on a plain lowercase letter; everything else stays English.
        return isLower(key.sym) && !key.shift ? KeyDecision::engine(Char, key.sym) : KeyDecision{};
    }
    const uint32_t s = key.sym;
    // First, so that a `-` or `=` trigger is not taken for paging.
    if (composition.auxiliaryTrigger != 0 && s == composition.auxiliaryTrigger) {
        return KeyDecision::engine(Char, s);
    }
    if (isLower(s) || isUpper(s) || s == '\'') {
        return KeyDecision::engine(Char, s);
    }
    if (s >= '1' && s <= '9') {
        const uint32_t offset = s - '1';
        if (offset >= composition.candidateCount) {
            return {KeyAction::Consume};
        }
        return KeyDecision::engine(Select, uint64_t{composition.windowStart} + offset);
    }
    switch (s) {
    case sym::Space:
        return KeyDecision::engine(Space);
    case sym::Return:
    case sym::KpEnter:
        return KeyDecision::engine(Enter);
    case sym::BackSpace:
        return KeyDecision::engine(Backspace);
    case sym::Escape:
        return KeyDecision::engine(Escape);
    case sym::Left:
        return KeyDecision::engine(MoveSelection, 0, -1);
    case sym::Right:
        return KeyDecision::engine(MoveSelection, 0, 1);
    case sym::Tab:
        return KeyDecision::engine(MoveSelection, 0, key.shift ? -1 : 1);
    case sym::IsoLeftTab:
        return KeyDecision::engine(MoveSelection, 0, -1);
    case sym::Up:
    case sym::PageUp:
    case '-':
        return KeyDecision::engine(MovePage, 0, -1);
    case sym::Down:
    case sym::PageDown:
    case '=':
        return KeyDecision::engine(MovePage, 0, 1);
    default:
        return {isPrintable(s) ? KeyAction::CommitThenPass : KeyAction::Consume};
    }
}

// Shift, Control, Alt, Super and the like, and the ISO level shifts such as AltGr.
constexpr bool isModifier(uint32_t s) {
    return (s >= 0xffe1 && s <= 0xffee) || (s >= 0xfe01 && s <= 0xfe0f);
}

// Keys that mean nothing inside the auxiliary segment close it first and then act on the plain
// pinyin, so that they are neither swallowed nor confirm a filtered candidate. Shortcuts close it
// too and then go to the application.
constexpr bool leavesAuxiliary(const KeyPress &key, const Composition &composition) {
    if (!composition.active || !composition.inAuxiliary || isModifier(key.sym)) {
        return false;
    }
    if (key.ctrl || key.alt || key.super) {
        return true;
    }
    if (key.sym == composition.auxiliaryTrigger) {
        return false;
    }
    return isUpper(key.sym) || key.sym == '\'' ||
           decide(key, composition).action == KeyAction::CommitThenPass;
}

} // namespace lingxi

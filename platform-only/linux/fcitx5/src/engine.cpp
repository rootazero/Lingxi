#include "engine.h"

#include <cstdlib>
#include <ctime>
#include <filesystem>
#include <string_view>
#include <vector>

#include <fcitx-config/iniparser.h>
#include <fcitx-utils/log.h>
#include <fcitx-utils/textformatflags.h>
#include <fcitx/candidatelist.h>
#include <fcitx/inputpanel.h>
#include <fcitx/text.h>
#include <fcitx/userinterface.h>

#include "config_apply.h"
#include "lingxi_track_a.h"

namespace lingxi {

// Everything a frame borrows, copied before the next call on the handle invalidates it.
struct FrameCopy {
    uint64_t generation = 0;
    std::string commit;
    std::string committed;
    std::string pending;
    std::vector<std::string> candidates;
    uint32_t windowStart = 0;
    uint32_t highlight = 0;
    bool persist = false;
    // Filled by readDisplay: the trigger while auxiliary codes can be used, and the typed
    // "trigger + code" while the auxiliary segment is open.
    uint32_t auxiliaryTrigger = 0;
    std::string auxiliarySegment;
};

namespace {

static_assert(static_cast<uint32_t>(EngineEvent::Char) == LX_EV_CHAR);
static_assert(static_cast<uint32_t>(EngineEvent::Backspace) == LX_EV_BACKSPACE);
static_assert(static_cast<uint32_t>(EngineEvent::Space) == LX_EV_SPACE);
static_assert(static_cast<uint32_t>(EngineEvent::Enter) == LX_EV_ENTER);
static_assert(static_cast<uint32_t>(EngineEvent::Select) == LX_EV_SELECT);
static_assert(static_cast<uint32_t>(EngineEvent::MoveSelection) == LX_EV_MOVE_SELECTION);
static_assert(static_cast<uint32_t>(EngineEvent::MovePage) == LX_EV_MOVE_PAGE);
static_assert(static_cast<uint32_t>(EngineEvent::Escape) == LX_EV_ESCAPE);
static_assert(static_cast<uint32_t>(AuxiliaryRule::None) == LX_AUXILIARY_RULE_NONE);
static_assert(static_cast<uint32_t>(AuxiliaryRule::FirstLast) == LX_AUXILIARY_RULE_FIRST_LAST);
static_assert(static_cast<uint32_t>(AuxiliaryRule::Stroke) == LX_AUXILIARY_RULE_STROKE);

constexpr uint32_t PageSize = 8; // matches the Windows host default
constexpr uint64_t PersistDelayUs = 2'000'000;
constexpr const char *ConfigFile = "conf/lingxi.conf";

LxBytes bytes(std::string_view s) {
    return {reinterpret_cast<const uint8_t *>(s.data()), static_cast<uint32_t>(s.size()), 0};
}

std::string text(LxBytes b) {
    return b.len == 0 ? std::string() : std::string(reinterpret_cast<const char *>(b.ptr), b.len);
}

uint64_t nowMs() { return fcitx::now(CLOCK_MONOTONIC) / 1000; }

uint32_t learningDay() { return static_cast<uint32_t>(std::time(nullptr) / 86400); }

std::optional<std::string> env(const char *name) {
    const char *value = std::getenv(name);
    return value ? std::optional<std::string>(value) : std::nullopt;
}

std::optional<FrameCopy> copyFrame(const LxFrame *frame) {
    if (!frame || frame->size != sizeof(LxFrame) || frame->version != LX_ABI_VERSION ||
        frame->candidate_abi_version != LX_CANDIDATE_ABI_VERSION ||
        frame->candidate_stride != sizeof(LxCandidate) || frame->error_code != Ok ||
        (frame->preedit_count && !frame->preedit_ptr) ||
        (frame->candidate_count && !frame->candidates_ptr)) {
        return std::nullopt;
    }
    FrameCopy copy;
    copy.generation = frame->generation;
    copy.commit = text(frame->commit);
    for (uint32_t i = 0; i < frame->preedit_count; ++i) {
        const LxPreedit &item = frame->preedit_ptr[i];
        (item.kind == LX_PREEDIT_KIND_COMMITTED ? copy.committed : copy.pending) += text(item.text);
    }
    for (uint32_t i = 0; i < frame->candidate_count; ++i) {
        copy.candidates.push_back(text(frame->candidates_ptr[i].text));
    }
    copy.windowStart = frame->window_start;
    copy.highlight = frame->highlight;
    copy.persist = frame->persist_hint != 0;
    return copy;
}

class Candidate final : public fcitx::CandidateWord {
public:
    Candidate(Engine *engine, std::string word, uint64_t publication, uint32_t index)
        : CandidateWord(fcitx::Text(std::move(word))), engine_(engine),
          publication_(publication), index_(index) {}

    void select(fcitx::InputContext *ic) const override { engine_->selectCandidate(ic, publication_, index_); }

private:
    Engine *engine_;
    uint64_t publication_;
    uint32_t index_;
};

void setPreedit(fcitx::InputContext *ic, const std::string &value) {
    fcitx::Text preedit;
    if (!value.empty()) {
        preedit.append(value, fcitx::TextFormatFlag::Underline);
        preedit.setCursor(static_cast<int>(value.size()));
    }
    auto &panel = ic->inputPanel();
    if (ic->capabilityFlags().test(fcitx::CapabilityFlag::Preedit)) {
        panel.setClientPreedit(preedit);
    } else {
        panel.setPreedit(preedit);
    }
}

void refresh(fcitx::InputContext *ic) {
    ic->updatePreedit();
    ic->updateUserInterface(fcitx::UserInterfaceComponent::InputPanel);
}

// Shown while Lingxi is being activated. Not AuxUp: fcitx5 writes the input method name there
// right after activation.
void showNotice(fcitx::InputContext *ic, const std::string &message) {
    ic->inputPanel().setAuxDown(fcitx::Text(message));
    ic->updateUserInterface(fcitx::UserInterfaceComponent::InputPanel);
}

std::string voiceFailure(const json::Object &event) {
    static const std::map<std::string, std::string, std::less<>> messages = {
        {"no_speech", "没有听到语音"},
        {"microphone_unavailable", "麦克风不可用"},
        {"model_missing", "未安装语音模型"},
        {"model_invalid", "语音模型无法加载"},
    };
    const auto code = event.find("code");
    if (code == event.end()) {
        return "语音识别失败";
    }
    const auto known = messages.find(code->second);
    return known != messages.end() ? known->second : "语音识别失败：" + code->second;
}

bool sensitive(const fcitx::InputContext *ic) {
    const auto flags = ic->capabilityFlags();
    return flags.test(fcitx::CapabilityFlag::Password) ||
           flags.test(fcitx::CapabilityFlag::Sensitive);
}

} // namespace

Engine::Engine(fcitx::Instance *instance)
    : instance_(instance),
      dictionaryCommand_(
          instance->eventLoop(),
          [this](const std::string &line) {
              FCITX_INFO() << "lingxi-dict: " << line;
              constexpr std::string_view prefix = "lingxi-dict: ";
              dictionaryLine_ = line.starts_with(prefix) ? line.substr(prefix.size()) : line;
              if (detail::isDisplayText(dictionaryLine_)) {
                  showDictionaryStatus("词库：" + dictionaryLine_);
              }
          },
          [this](bool succeeded) {
              if (succeeded) {
                  // Switching to Lingxi may already have opened the release; opening it again
                  // here would drop a composition.
                  if (!host_) {
                      loadDictionaries();
                  }
                  showDictionaryStatus(host_ ? "词库已就绪" : hostError_);
              } else {
                  showDictionaryStatus(
                      "未能下载词库：" +
                      (detail::isDisplayText(dictionaryLine_) ? dictionaryLine_ : "原因未知") +
                      "。可运行 lingxi-dict update 重试");
              }
          }),
      voiceClient_(
          instance->eventLoop(), [this](const json::Object &e) { onVoiceEvent(e); },
          [this] { onVoiceExit(); }) {
    reloadConfig();
    paths_ = resolvePaths(env);
    if (!paths_) {
        hostError_ = "无法确定配置目录（HOME 未设置）";
        return;
    }
    std::error_code ec;
    std::filesystem::create_directories(paths_->learning, ec);
    if (ec) {
        paths_->learning.clear();
    }
    loadDictionaries();
    if (!host_ && !paths_->overridden && !std::filesystem::exists(paths_->base, ec)) {
        downloadDictionaries();
    }
}

lx_host *Engine::createHost(const OfficialRelease &source) {
    const std::string base = source.base.string();
    const std::string domain = source.domain.string();
    const std::string english = source.english.string();
    const std::string emoji = source.emoji.string();
    LxHostConfig config{};
    config.size = sizeof(LxHostConfig);
    config.version = LX_HOST_CONFIG_VERSION;
    config.dict_path = bytes(base);
    config.learn_dir = bytes(paths_->learning);
    config.page_size = PageSize;
    config.scheme = 0; // quanpin
    config.jianpin_enabled = 1;
    config.max_candidates = 64;
    config.english_path = bytes(english);
    config.emoji_path = bytes(emoji);
    config.english_candidates_enabled = 1;
    config.emoji_candidates_enabled = 1;
    lx_host *host = nullptr;
    const LxStatus status = domain.empty()
                                ? lx_host_create(&config, &host)
                                : lx_host_create_with_domain(&config, bytes(domain), &host);
    if (status != Ok) {
        FCITX_ERROR() << "lingxi: lx_host_create(" << base << ") failed: " << status;
        return nullptr;
    }
    FCITX_INFO() << "lingxi: dictionary " << base << (domain.empty() ? "" : " + domain");
    return host;
}

void Engine::loadDictionaries() {
    releaseStamp_ = releaseStamp();
    // The replacement reads the learning files, so they must be complete first.
    if (host_ && lx_host_persist(host_) != Ok) {
        FCITX_WARN() << "lingxi: persisting learning data failed";
    }
    lx_host *next = nullptr;
    if (!paths_->overridden) {
        if (const auto release = readOfficialRelease(paths_->dictionaries)) {
            next = createHost(*release);
        }
    }
    std::error_code ec;
    if (!next && std::filesystem::is_regular_file(paths_->base, ec)) {
        OfficialRelease manual;
        manual.base = paths_->base;
        if (std::filesystem::is_regular_file(paths_->domain, ec)) {
            manual.domain = paths_->domain;
        }
        next = createHost(manual);
    }
    if (!next) {
        hostError_ = "词库缺失或无法打开，可运行 lingxi-dict update 下载";
        return;
    }
    if (host_) {
        lx_host_destroy(host_);
    }
    host_ = next;
    composition_ = {};
    hostError_.clear();
    lx_host_set_learning_day(host_, learningDay());
    applied_ = AppliedAuxiliary{};
    applyAuxiliary();
}

// Changes whenever lingxi-dict activates a release.
std::filesystem::file_time_type Engine::releaseStamp() const {
    std::error_code ec;
    return std::filesystem::last_write_time(paths_->dictionaries + "/active.json", ec);
}

// Tried once per start; afterwards the user decides, with the command the notice names.
void Engine::downloadDictionaries() {
    if (dictionaryCommand_.start(
            env("LINGXI_DICT_COMMAND").value_or(LINGXI_DICT_COMMAND_DEFAULT))) {
        hostError_ = "正在下载词库…";
    }
}

void Engine::showDictionaryStatus(const std::string &status) {
    if (!host_) {
        hostError_ = status;
    }
    auto *ic = instance_->mostRecentInputContext();
    if (ic && ic->hasFocus() && !composition_.active && instance_->inputMethod(ic) == "lingxi") {
        showNotice(ic, status);
    }
}

std::vector<AuxiliaryTable> Engine::auxiliaryTables() const {
    return paths_ ? listAuxiliaryTables(paths_->dictionaries, paths_->auxiliaryTables)
                  : std::vector<AuxiliaryTable>{};
}

Engine::~Engine() {
    if (host_) {
        lx_host_persist(host_);
        lx_host_destroy(host_);
    }
}

void Engine::reloadConfig() {
    fcitx::readAsIni(config_, ConfigFile);
    applyAuxiliary();
}

void Engine::setConfig(const fcitx::RawConfig &raw) {
    const auto enabled = raw.get("AuxiliaryEnabled");
    if (enabled && !validEnabledValue(enabled->value())) {
        FCITX_WARN() << "lingxi: invalid AuxiliaryEnabled value";
        return;
    }
    fcitx::RawConfig current;
    config_.save(current);
    Config candidate;
    candidate.load(current);
    candidate.load(raw, true);
    // As on reload, planAuxiliary reports invalid triggers and missing tables
    // without discarding the user's selection in the configuration tool.
    if (!saveConfig(
            candidate, [](const Config &next) { return fcitx::safeSaveAsIni(next, ConfigFile); },
            [this](const Config &next) {
                fcitx::RawConfig saved;
                next.save(saved);
                config_.load(saved);
                applyAuxiliary();
            })) {
        FCITX_WARN() << "lingxi: the settings could not be written";
    }
}

const fcitx::Configuration *Engine::getConfig() const {
    config_.auxiliaryTable.annotation().choices =
        auxiliaryChoices(auxiliaryTables(), *config_.auxiliaryTable);
    return &config_;
}

void Engine::applyAuxiliary() {
    if (!host_) {
        return;
    }
    const AuxiliaryPlan plan =
        planAuxiliary(*config_.auxiliaryEnabled, *config_.auxiliaryTrigger,
                      *config_.auxiliaryTable, auxiliaryTables());
    AppliedAuxiliary next{.enabled = plan.enabled, .trigger = plan.trigger};
    if (plan.table) {
        std::error_code ec;
        next.table = plan.table->path;
        next.rule = plan.table->rule;
        next.usable = plan.table->usable;
        next.modified = std::filesystem::last_write_time(next.table, ec);
        next.size = std::filesystem::file_size(next.table, ec);
    }
    const auto report = [this](const std::string &problem) {
        if (!problem.empty() && problem != auxiliaryProblem_) {
            FCITX_WARN() << "lingxi: auxiliary codes unavailable: " << problem;
        }
        auxiliaryProblem_ = problem;
    };
    if (next == applied_) {
        // With a table in place its load result still stands.
        if (!plan.table) {
            report(plan.problem);
        }
        return;
    }
    applied_ = next;

    std::string problem = plan.problem;
    // A disabled setup still needs a trigger the core accepts.
    const LxAuxiliaryConfig config{sizeof(LxAuxiliaryConfig),
                                   LX_AUXILIARY_VERSION,
                                   plan.enabled,
                                   plan.enabled ? plan.trigger : uint32_t{';'},
                                   0,  // show_annotations
                                   1,  // keep_empty
                                   0,
                                   0};
    if (lx_host_set_auxiliary_config(host_, &config) != Ok) {
        problem = "内核拒绝了辅助码设置";
        applied_.reset();
    }
    LxAuxiliaryImportStats stats{};
    bool loaded = false;
    if (plan.table && problem.empty()) {
        const std::string path = plan.table->path.string();
        const std::string name = "码表“" + plan.table->id + "”";
        if (lx_host_load_auxiliary_table(host_, bytes(path),
                                         static_cast<uint32_t>(plan.table->rule), &stats) != Ok) {
            problem = name + "无法载入";
        } else if (stats.usable != plan.table->usable) {
            problem = name + "的记录数与元数据不符";
        } else {
            loaded = true;
        }
    }
    // A failed load keeps the previous table in the core; no other table may stand in.
    if (!loaded) {
        if (plan.table) {
            applied_.reset();
        }
        lx_host_load_auxiliary_table(host_, LxBytes{}, LX_AUXILIARY_RULE_NONE, &stats);
    }
    report(problem);

    // The core dropped any open auxiliary segment and republished; show that, committing nothing.
    auto *ic = compositionTarget_.get();
    if (!composition_.active || !ic) {
        return;
    }
    const LxFrame *frame = nullptr;
    if (lx_host_current_frame(host_, &frame) != Ok) {
        return;
    }
    if (auto copy = copyFrame(frame)) {
        readDisplay(*copy);
        render(ic, std::move(*copy));
    }
}

void Engine::activate(const fcitx::InputMethodEntry &, fcitx::InputContextEvent &event) {
    auto *ic = event.inputContext();
    // lingxi-dict may have been run since: a new release, or the table that was missing.
    if (paths_ && !composition_.active) {
        if (releaseStamp() != releaseStamp_) {
            loadDictionaries();
        } else if (!auxiliaryProblem_.empty()) {
            applyAuxiliary();
        }
    }
    if (!host_) {
        showNotice(ic, hostError_);
        return;
    }
    lx_host_set_learning_day(host_, learningDay());
    if (!auxiliaryProblem_.empty()) {
        showNotice(ic, "辅助码已暂停：" + auxiliaryProblem_);
    }
}

void Engine::deactivate(const fcitx::InputMethodEntry &entry, fcitx::InputContextEvent &event) {
    if (voiceTarget_.get() == event.inputContext()) {
        cancelVoice();
    }
    reset(entry, event);
}

void Engine::reset(const fcitx::InputMethodEntry &, fcitx::InputContextEvent &event) {
    clearComposition(event.inputContext());
}

void Engine::clearComposition(fcitx::InputContext *ic) {
    if (host_ && composition_.active) {
        const LxEvent reset{sizeof(LxEvent), LX_ABI_VERSION, LX_EV_RESET, 0, nowMs(), 0, 0};
        const LxFrame *frame = nullptr;
        lx_host_process(host_, &reset, &frame);
    }
    composition_ = {};
    ic->inputPanel().reset();
    refresh(ic);
}

void Engine::keyEvent(const fcitx::InputMethodEntry &, fcitx::KeyEvent &event) {
    if (voiceKeyEvent(event) || event.isRelease()) {
        return;
    }
    auto *ic = event.inputContext();
    if (voiceMessage_) {
        voiceMessage_ = false;
        ic->inputPanel().setAuxUp({});
        refresh(ic);
    }
    if (!host_) {
        return;
    }
    const fcitx::Key &key = event.key();
    const auto states = key.states();
    const KeyPress press{static_cast<uint32_t>(key.sym()), states.test(fcitx::KeyState::Shift),
                         states.test(fcitx::KeyState::Ctrl), states.test(fcitx::KeyState::Alt),
                         states.test(fcitx::KeyState::Super) ||
                             states.test(fcitx::KeyState::Super2)};
    if (leavesAuxiliary(press, composition_)) {
        process(ic, EngineEvent::Escape);
    }
    Composition composition = composition_;
    if (composition.active && composition.auxiliaryTrigger != 0 &&
        press.sym == composition.auxiliaryTrigger) {
        // Pinyin with an unfinished syllable cannot take a code; the key then stays punctuation.
        uint8_t accepted = 0;
        if (lx_host_can_accept_input_key(host_, static_cast<uint8_t>(press.sym), &accepted) != Ok ||
            !accepted) {
            composition.auxiliaryTrigger = 0;
        }
    }
    const KeyDecision decision = decide(press, composition);
    switch (decision.action) {
    case KeyAction::Pass:
        return;
    case KeyAction::Consume:
        event.filterAndAccept();
        return;
    case KeyAction::Engine:
        if (process(ic, decision.event, decision.arg0, decision.delta) || composition_.active) {
            event.filterAndAccept();
        }
        return;
    case KeyAction::CommitThenPass:
        // Punctuation confirms the highlighted candidate first, like Space, and then reaches
        // the application; if nothing could be confirmed the key must not leak mid-word.
        process(ic, EngineEvent::Space);
        if (composition_.active) {
            event.filterAndAccept();
        }
        return;
    }
}

void Engine::selectCandidate(fcitx::InputContext *ic, uint64_t publication, uint32_t index) {
    if (!ic || ic != compositionTarget_.get() || !composition_.acceptsCandidate(publication, index)) {
        return;
    }
    process(ic, EngineEvent::Select, index);
}

bool Engine::process(fcitx::InputContext *ic, EngineEvent kind, uint64_t arg0, int16_t delta) {
    const uint64_t started = fcitx::now(CLOCK_MONOTONIC);
    const LxEvent event{sizeof(LxEvent),
                        LX_ABI_VERSION,
                        static_cast<uint32_t>(kind),
                        0,
                        nowMs(),
                        arg0,
                        static_cast<uint64_t>(static_cast<int64_t>(delta))};
    const LxFrame *frame = nullptr;
    uint64_t token = 0;
    const auto intent = composition_.explicitSelection(kind) ? LX_SELECTION_INTENT_EXPLICIT
                                                             : LX_SELECTION_INTENT_PASSIVE;
    const LxStatus status = lx_host_process_deferred(host_, &event, intent, &frame, &token);
    auto copy = status == Ok ? copyFrame(frame) : std::nullopt;
    // commitString has no acknowledgement or synchronous document readback. Reject
    // learning after copying the borrowed frame, even if the frame was malformed.
    if (token != 0) {
        lx_host_finish_selection(host_, token, 0);
    }
    if (!copy) {
        // The core keeps its previous frame on failure, so the visible state stays valid.
        FCITX_WARN() << "lingxi: lx_host_process_deferred(" << static_cast<uint32_t>(kind)
                     << ") failed: " << status;
        return false;
    }
    readDisplay(*copy);
    const uint64_t coreDone = fcitx::now(CLOCK_MONOTONIC);
    if (!copy->commit.empty()) {
        ic->commitString(copy->commit);
    }
    const bool persist = copy->persist;
    const bool navigated = kind == EngineEvent::MoveSelection && !copy->candidates.empty();
    render(ic, std::move(*copy));
    composition_.navigated = navigated;
    if (persist) {
        schedulePersist();
    }
    FCITX_DEBUG() << "lingxi: key " << static_cast<uint32_t>(kind) << " took "
                  << fcitx::now(CLOCK_MONOTONIC) - started << "us core "
                  << coreDone - started << "us";
    return true;
}

void Engine::readDisplay(FrameCopy &copy) {
    if (!copy.pending.empty()) {
        LxBytes display{};
        if (lx_host_display_pinyin(host_, copy.generation, &display) == Ok && display.len) {
            copy.pending = text(display);
        }
    }
    LxAuxiliaryView view{};
    if (lx_host_auxiliary_view(host_, copy.generation, &view) != Ok ||
        view.size != sizeof(LxAuxiliaryView) || view.version != LX_AUXILIARY_VERSION) {
        return;
    }
    constexpr uint32_t usable = LX_AUXILIARY_ENABLED | LX_AUXILIARY_AVAILABLE;
    if ((view.flags & usable) == usable) {
        copy.auxiliaryTrigger = view.trigger;
    }
    if (view.flags & LX_AUXILIARY_ACTIVE) {
        copy.auxiliarySegment = static_cast<char>(view.trigger) + text(view.code);
    }
}

void Engine::render(fcitx::InputContext *ic, FrameCopy copy) {
    // The frame's preedit holds the pinyin keys only, never the auxiliary segment.
    const std::string preedit = copy.committed + copy.pending + copy.auxiliarySegment;
    composition_ = {!preedit.empty(), copy.windowStart,
                    static_cast<uint32_t>(copy.candidates.size()), copy.auxiliaryTrigger,
                    !copy.auxiliarySegment.empty(), ++publication_};
    compositionTarget_ = ic->watch();

    auto &panel = ic->inputPanel();
    panel.reset();
    setPreedit(ic, preedit);
    if (!copy.candidates.empty()) {
        auto list = std::make_unique<fcitx::CommonCandidateList>();
        list->setPageSize(static_cast<int>(copy.candidates.size()));
        std::vector<std::string> labels;
        for (size_t i = 0; i < copy.candidates.size(); ++i) {
            labels.push_back(std::to_string(i + 1) + ". ");
            list->append<Candidate>(this, std::move(copy.candidates[i]), composition_.publication,
                                    copy.windowStart + static_cast<uint32_t>(i));
        }
        list->setLabels(labels);
        if (copy.highlight >= copy.windowStart &&
            copy.highlight - copy.windowStart < labels.size()) {
            list->setGlobalCursorIndex(static_cast<int>(copy.highlight - copy.windowStart));
        }
        panel.setCandidateList(std::move(list));
    } else if (copy.auxiliarySegment.size() > 1) {
        // More than the trigger: a code was typed and it filtered everything out.
        panel.setAuxDown(fcitx::Text("无匹配候选"));
    }
    refresh(ic);
}

void Engine::schedulePersist() {
    // Learning writes happen off the key path, a moment after typing pauses.
    if (persistTimer_) {
        persistTimer_->setTime(fcitx::now(CLOCK_MONOTONIC) + PersistDelayUs);
        persistTimer_->setOneShot();
        return;
    }
    persistTimer_ = instance_->eventLoop().addTimeEvent(
        CLOCK_MONOTONIC, fcitx::now(CLOCK_MONOTONIC) + PersistDelayUs, 0,
        [this](fcitx::EventSourceTime *, uint64_t) {
            if (host_ && lx_host_persist(host_) != Ok) {
                FCITX_WARN() << "lingxi: persisting learning data failed";
            }
            return true;
        });
}

// Hold-to-talk: pressing the voice key starts a session, releasing it (or any of its
// modifiers) stops it, Escape cancels it. Returns true when the event was voice input.
bool Engine::voiceKeyEvent(fcitx::KeyEvent &event) {
    const fcitx::Key &key = event.key();
    if (voice_ == Voice::Idle) {
        if (event.isRelease() || !key.checkKeyList(*config_.voiceKey)) {
            return false;
        }
        event.filterAndAccept();
        startVoice(event.inputContext());
        return true;
    }
    if (voice_ == Voice::Finishing) {
        // Auto-repeat or a new press while the last words are recognized stays with voice.
        if (event.isRelease() || !key.checkKeyList(*config_.voiceKey)) {
            return false;
        }
        event.filterAndAccept();
        return true;
    }
    if (!event.isRelease()) {
        // The hotkey's modifiers are still held, so this arrives as e.g. Control+Alt+Escape.
        if (key.sym() == FcitxKey_Escape) {
            event.filterAndAccept();
            cancelVoice();
            return true;
        }
        // Auto-repeat of the held combination.
        if (key.checkKeyList(*config_.voiceKey)) {
            event.filterAndAccept();
            return true;
        }
        return false;
    }
    bool trigger = key.isModifier();
    for (const auto &hotkey : *config_.voiceKey) {
        trigger = trigger || hotkey.sym() == key.sym();
    }
    if (trigger) {
        stopVoice();
    }
    return trigger;
}

void Engine::startVoice(fcitx::InputContext *ic) {
    FCITX_DEBUG() << "lingxi: voice key, capabilities 0x" << std::hex
                  << ic->capabilityFlags().toInteger() << std::dec;
    if (sensitive(ic)) {
        showVoice({}, "此处不支持语音输入");
        voiceMessage_ = true;
        return;
    }
    if (composition_.active) {
        clearComposition(ic);
    }
    voiceTarget_ = ic->watch();
    if (!voiceClient_.running()) {
        voiceReady_ = false;
        voiceSession_ = 0;
        std::string helper = *config_.voiceHelper;
        if (helper.empty()) {
            helper = env("LINGXI_VOICE_HELPER").value_or(LINGXI_VOICE_HELPER_DEFAULT);
        }
        if (!voiceClient_.start(helper)) {
            showVoice({}, "语音服务无法启动");
            voiceMessage_ = true;
            return;
        }
    }
    voice_ = Voice::Loading;
    if (voiceReady_) {
        sendVoiceStart();
    } else {
        showVoice({}, "正在加载语音模型…");
    }
}

void Engine::sendVoiceStart() {
    ++voiceSession_;
    voiceClient_.send(R"({"cmd":"start"})");
}

void Engine::stopVoice() {
    if (voice_ == Voice::Listening) {
        voice_ = Voice::Finishing;
        voiceClient_.send(R"({"cmd":"stop"})");
    } else if (voice_ == Voice::Loading) {
        cancelVoice();
    }
}

void Engine::cancelVoice() {
    if (voice_ == Voice::Idle) {
        return;
    }
    // A pending start that the helper has not acknowledged is cancelled by `cancel` too: the
    // helper answers `idle` to it, which `onVoiceEvent` ignores while Idle.
    voiceClient_.send(R"({"cmd":"cancel"})");
    voice_ = Voice::Idle;
    showVoice({}, {});
}

void Engine::showVoice(const std::string &preedit, const std::string &status) {
    auto *ic = voiceTarget_.get();
    if (!ic) {
        ic = instance_->mostRecentInputContext();
    }
    if (!ic || !ic->hasFocus()) {
        return;
    }
    setPreedit(ic, preedit);
    ic->inputPanel().setAuxUp(status.empty() ? fcitx::Text() : fcitx::Text("语音：" + status));
    refresh(ic);
}

void Engine::onVoiceEvent(const json::Object &event) {
    const auto field = [&](std::string_view name) {
        const auto it = event.find(name);
        return it == event.end() ? std::string() : it->second;
    };
    const std::string kind = field("event");
    FCITX_DEBUG() << "lingxi: voice event " << kind;
    if (kind == "ready") {
        voiceReady_ = true;
        if (voice_ == Voice::Loading) {
            sendVoiceStart();
        }
        return;
    }
    if (voice_ == Voice::Idle) {
        return; // late events of a cancelled session
    }
    // A release and a new press can both reach the helper before the abandoned session's
    // terminal event comes back; only the current session may move the state.
    if (const auto it = event.find("session");
        it != event.end() && it->second != std::to_string(voiceSession_)) {
        return;
    }
    if (kind == "listening") {
        if (voice_ == Voice::Loading) {
            voice_ = Voice::Listening;
            showVoice({}, "正在听…");
        }
    } else if (kind == "partial") {
        showVoice(field("text"), voice_ == Voice::Finishing ? "正在识别…" : "正在听…");
    } else if (kind == "recognizing") {
        showVoice({}, "正在识别…");
    } else if (kind == "final") {
        voice_ = Voice::Idle;
        showVoice({}, {});
        auto *ic = voiceTarget_.get();
        const std::string result = field("text");
        if (ic && ic->hasFocus() && !result.empty()) {
            ic->commitString(result);
        }
    } else if (kind == "failed") {
        voice_ = Voice::Idle;
        showVoice({}, voiceFailure(event));
        voiceMessage_ = true;
    } else if (kind == "cancelled") {
        voice_ = Voice::Idle;
        showVoice({}, {});
    }
}

void Engine::onVoiceExit() {
    voiceReady_ = false;
    if (voice_ != Voice::Idle) {
        voice_ = Voice::Idle;
        showVoice({}, "语音服务已退出");
        voiceMessage_ = true;
    }
}

} // namespace lingxi

FCITX_ADDON_FACTORY(lingxi::Factory);

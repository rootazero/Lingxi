// fcitx5 input method host for the Lingxi core (Track A C ABI) plus hold-to-talk voice input.
#pragma once

#include <cstdint>
#include <filesystem>
#include <memory>
#include <optional>
#include <string>

#include <fcitx-config/configuration.h>
#include <fcitx-utils/event.h>
#include <fcitx-utils/key.h>
#include <fcitx-utils/trackableobject.h>
#include <fcitx/addonfactory.h>
#include <fcitx/addonmanager.h>
#include <fcitx/inputcontext.h>
#include <fcitx/inputmethodengine.h>
#include <fcitx/instance.h>

#include "auxiliary.h"
#include "dictionary_command.h"
#include "keymap.h"
#include "official.h"
#include "paths.h"
#include "voice_client.h"

struct lx_host;

namespace lingxi {

// Makes fcitx5's configuration tool show the table option as a drop-down of ids and names.
struct TableChoices {
    AuxiliaryChoices choices;

    bool skipDescription() const { return false; }
    bool skipSave() const { return false; }
    void dumpDescription(fcitx::RawConfig &config) const {
        config.setValueByPath("IsEnum", "True");
        for (size_t i = 0; i < choices.size(); ++i) {
            config.setValueByPath("Enum/" + std::to_string(i), choices[i].first);
            config.setValueByPath("EnumI18n/" + std::to_string(i), choices[i].second);
        }
    }
};

FCITX_CONFIGURATION(
    Config,
    fcitx::KeyListOption voiceKey{this,
                                  "VoiceKey",
                                  "语音输入（按住说话）",
                                  {fcitx::Key("Control+Alt+V")},
                                  fcitx::KeyListConstrain()};
    fcitx::Option<std::string> voiceHelper{this, "VoiceHelper", "语音辅助进程路径", ""};
    fcitx::Option<bool> auxiliaryEnabled{this, "AuxiliaryEnabled", "启用辅助码", false};
    fcitx::Option<std::string> auxiliaryTrigger{this, "AuxiliaryTrigger",
                                                "辅助码触发键（一个 ASCII 标点，不含 '）", ";"};
    fcitx::Option<std::string, fcitx::NoConstrain<std::string>,
                  fcitx::DefaultMarshaller<std::string>, TableChoices>
        auxiliaryTable{this, "AuxiliaryTable", "辅助码表", DefaultTable};);

struct FrameCopy;

class Engine final : public fcitx::InputMethodEngineV2 {
public:
    explicit Engine(fcitx::Instance *instance);
    ~Engine() override;

    void keyEvent(const fcitx::InputMethodEntry &entry, fcitx::KeyEvent &event) override;
    void activate(const fcitx::InputMethodEntry &entry, fcitx::InputContextEvent &event) override;
    void deactivate(const fcitx::InputMethodEntry &entry,
                    fcitx::InputContextEvent &event) override;
    void reset(const fcitx::InputMethodEntry &entry, fcitx::InputContextEvent &event) override;

    void reloadConfig() override;
    const fcitx::Configuration *getConfig() const override;
    void setConfig(const fcitx::RawConfig &raw) override;

    void selectCandidate(fcitx::InputContext *ic, uint64_t publication, uint32_t index);

private:
    enum class Voice { Idle, Loading, Listening, Finishing };

    bool process(fcitx::InputContext *ic, EngineEvent event, uint64_t arg0 = 0,
                 int16_t delta = 0);
    void clearComposition(fcitx::InputContext *ic);
    void schedulePersist();
    void readDisplay(FrameCopy &copy);
    void render(fcitx::InputContext *ic, FrameCopy copy);
    // Opens the official release, or else the files placed by hand. Keeps the current
    // dictionaries when nothing can be opened. Never called on the key path.
    void loadDictionaries();
    lx_host *createHost(const OfficialRelease &source);
    std::filesystem::file_time_type releaseStamp() const;
    void downloadDictionaries();
    void showDictionaryStatus(const std::string &status);
    std::vector<AuxiliaryTable> auxiliaryTables() const;
    // Reads the table directories, so it never runs on the key path.
    void applyAuxiliary();

    bool voiceKeyEvent(fcitx::KeyEvent &event);
    void startVoice(fcitx::InputContext *ic);
    void stopVoice();
    void cancelVoice();
    void sendVoiceStart();
    void onVoiceEvent(const json::Object &event);
    void onVoiceExit();
    void showVoice(const std::string &preedit, const std::string &status);

    // What the core was last told, so that an unchanged setup is not loaded again.
    struct AppliedAuxiliary {
        bool enabled = false;
        uint8_t trigger = 0;
        std::filesystem::path table{};
        AuxiliaryRule rule = AuxiliaryRule::None;
        uint32_t usable = 0;
        std::filesystem::file_time_type modified{};
        uintmax_t size = 0;

        bool operator==(const AppliedAuxiliary &) const = default;
    };

    fcitx::Instance *instance_;
    mutable Config config_; // getConfig refreshes the table choices
    std::optional<Paths> paths_;
    lx_host *host_ = nullptr;
    std::string hostError_;
    std::filesystem::file_time_type releaseStamp_{};
    DictionaryCommand dictionaryCommand_;
    std::string dictionaryLine_; // the last one the command printed
    Composition composition_;
    uint64_t publication_ = 0;
    // The input context showing composition_, redrawn when the configuration changes under it.
    fcitx::TrackableObjectReference<fcitx::InputContext> compositionTarget_;
    std::unique_ptr<fcitx::EventSourceTime> persistTimer_;

    // Empty after a failed load: the same settings are then tried again, because a repaired file
    // may look unchanged.
    std::optional<AppliedAuxiliary> applied_ = AppliedAuxiliary{};
    std::string auxiliaryProblem_;

    VoiceClient voiceClient_;
    Voice voice_ = Voice::Idle;
    bool voiceReady_ = false;
    // Number of the latest session asked of the running helper. The helper numbers the starts
    // it accepts the same way, so events of any other session belong to an abandoned one.
    uint64_t voiceSession_ = 0;
    bool voiceMessage_ = false;
    fcitx::TrackableObjectReference<fcitx::InputContext> voiceTarget_;
};

class Factory final : public fcitx::AddonFactory {
public:
    fcitx::AddonInstance *create(fcitx::AddonManager *manager) override {
        return new Engine(manager->instance());
    }
};

} // namespace lingxi

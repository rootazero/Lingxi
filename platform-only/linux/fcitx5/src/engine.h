// fcitx5 input method host for the Lingxi core (Track A C ABI) plus hold-to-talk voice input.
#pragma once

#include <cstdint>
#include <memory>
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

#include "keymap.h"
#include "voice_client.h"

struct lx_host;

namespace lingxi {

FCITX_CONFIGURATION(
    Config,
    fcitx::KeyListOption voiceKey{this,
                                  "VoiceKey",
                                  "语音输入（按住说话）",
                                  {fcitx::Key("Control+Alt+V")},
                                  fcitx::KeyListConstrain()};
    fcitx::Option<std::string> voiceHelper{this, "VoiceHelper", "语音辅助进程路径", ""};);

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
    const fcitx::Configuration *getConfig() const override { return &config_; }
    void setConfig(const fcitx::RawConfig &raw) override;

    void selectCandidate(fcitx::InputContext *ic, uint32_t index);

private:
    enum class Voice { Idle, Loading, Listening, Finishing };

    bool process(fcitx::InputContext *ic, EngineEvent event, uint64_t arg0 = 0,
                 int16_t delta = 0);
    void clearComposition(fcitx::InputContext *ic);
    void schedulePersist();

    bool voiceKeyEvent(fcitx::KeyEvent &event);
    void startVoice(fcitx::InputContext *ic);
    void stopVoice();
    void cancelVoice();
    void sendVoiceStart();
    void onVoiceEvent(const json::Object &event);
    void onVoiceExit();
    void showVoice(const std::string &preedit, const std::string &status);

    fcitx::Instance *instance_;
    Config config_;
    lx_host *host_ = nullptr;
    std::string hostError_;
    Composition composition_;
    std::unique_ptr<fcitx::EventSourceTime> persistTimer_;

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

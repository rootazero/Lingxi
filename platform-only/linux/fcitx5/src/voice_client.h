// Runs `lingxi-voice serve` as a child process and exchanges JSON lines with it on the fcitx
// event loop. A crashed or missing helper only ends voice input; typing never waits on it.
#pragma once

#include <sys/types.h>

#include <functional>
#include <memory>
#include <string>
#include <string_view>
#include <vector>

#include <fcitx-utils/event.h>

#include "json_line.h"

namespace lingxi {

class VoiceClient {
public:
    using EventHandler = std::function<void(const json::Object &)>;
    using ExitHandler = std::function<void()>;

    VoiceClient(fcitx::EventLoop &loop, EventHandler onEvent, ExitHandler onExit);
    ~VoiceClient();
    VoiceClient(const VoiceClient &) = delete;
    VoiceClient &operator=(const VoiceClient &) = delete;

    bool running() const { return pid_ > 0; }
    // Spawns `helper serve`; a bare name is looked up on PATH.
    bool start(const std::string &helper);
    // Sends one command line; a failed write ends the helper.
    bool send(std::string_view line);

private:
    bool readable();
    void stop();

    fcitx::EventLoop &loop_;
    EventHandler onEvent_;
    ExitHandler onExit_;
    pid_t pid_ = -1;
    int fd_ = -1;
    std::string buffer_;
    std::unique_ptr<fcitx::EventSourceIO> io_;
    // Disabled source of an ended helper; it may be the dispatching source, so it is released
    // on the next start instead of inside its own callback.
    std::unique_ptr<fcitx::EventSourceIO> retired_;
    // Ended helpers not yet reaped; collected without blocking, or on destruction.
    std::vector<pid_t> zombies_;
};

} // namespace lingxi

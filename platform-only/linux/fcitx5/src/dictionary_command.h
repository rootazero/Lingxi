// Runs `lingxi-dict update` once in its own process: this one never uses the network.
#pragma once

#include <functional>
#include <memory>
#include <string>

#include <sys/types.h>

#include <fcitx-utils/event.h>

namespace lingxi {

class DictionaryCommand {
public:
    using LineHandler = std::function<void(const std::string &)>;
    using ExitHandler = std::function<void(bool succeeded)>;

    DictionaryCommand(fcitx::EventLoop &loop, LineHandler onLine, ExitHandler onExit);
    // Kills a running command; the next one cleans up what it left.
    ~DictionaryCommand();
    DictionaryCommand(const DictionaryCommand &) = delete;
    DictionaryCommand &operator=(const DictionaryCommand &) = delete;

    bool start(const std::string &program);

private:
    void readable();
    void finish();

    fcitx::EventLoop &loop_;
    LineHandler onLine_;
    ExitHandler onExit_;
    std::unique_ptr<fcitx::EventSourceIO> io_;
    std::string buffer_;
    pid_t pid_ = -1;
    int fd_ = -1;
};

} // namespace lingxi

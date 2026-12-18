#include "voice_client.h"

#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

#include <cerrno>
#include <chrono>
#include <thread>

#include <fcitx-utils/log.h>

extern char **environ;

namespace lingxi {
namespace {

// A model that answers with megabytes on one line is broken; drop it rather than grow.
constexpr size_t MaxLine = 1 << 20;

bool reaped(pid_t pid) {
    const pid_t r = waitpid(pid, nullptr, WNOHANG);
    return r == pid || (r < 0 && errno == ECHILD);
}

void reap(pid_t pid) {
    // Closing the socket is the helper's quit signal (EOF on stdin); give it a moment to
    // cancel cleanly before forcing it.
    for (int i = 0; i < 50; ++i) {
        if (reaped(pid)) {
            return;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
    }
    kill(pid, SIGKILL);
    waitpid(pid, nullptr, 0);
}

} // namespace

VoiceClient::VoiceClient(fcitx::EventLoop &loop, EventHandler onEvent, ExitHandler onExit)
    : loop_(loop), onEvent_(std::move(onEvent)), onExit_(std::move(onExit)) {}

VoiceClient::~VoiceClient() {
    io_.reset();
    retired_.reset();
    if (fd_ >= 0) {
        close(fd_);
    }
    if (pid_ > 0) {
        zombies_.push_back(pid_);
    }
    for (const pid_t pid : zombies_) {
        reap(pid);
    }
}

bool VoiceClient::start(const std::string &helper) {
    if (running()) {
        return true;
    }
    retired_.reset();
    std::erase_if(zombies_, reaped);
    int sv[2];
    if (socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, sv) != 0) {
        FCITX_WARN() << "lingxi: voice socketpair failed: " << errno;
        return false;
    }
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    // dup2 clears close-on-exec on the child's stdin/stdout copies only.
    posix_spawn_file_actions_adddup2(&actions, sv[1], STDIN_FILENO);
    posix_spawn_file_actions_adddup2(&actions, sv[1], STDOUT_FILENO);
    std::string serve = "serve";
    char *argv[] = {const_cast<char *>(helper.c_str()), serve.data(), nullptr};
    pid_t pid = -1;
    const int rc = posix_spawnp(&pid, helper.c_str(), &actions, nullptr, argv, environ);
    posix_spawn_file_actions_destroy(&actions);
    close(sv[1]);
    if (rc != 0) {
        FCITX_WARN() << "lingxi: cannot start voice helper " << helper << ": " << rc;
        close(sv[0]);
        return false;
    }
    fcntl(sv[0], F_SETFL, fcntl(sv[0], F_GETFL) | O_NONBLOCK);
    pid_ = pid;
    fd_ = sv[0];
    buffer_.clear();
    io_ = loop_.addIOEvent(fd_, {fcitx::IOEventFlag::In, fcitx::IOEventFlag::Hup},
                           [this](fcitx::EventSourceIO *, int, fcitx::IOEventFlags) {
                               return readable();
                           });
    return true;
}

bool VoiceClient::send(std::string_view line) {
    if (fd_ < 0) {
        return false;
    }
    std::string data(line);
    data += '\n';
    size_t sent = 0;
    while (sent < data.size()) {
        const ssize_t n = ::send(fd_, data.data() + sent, data.size() - sent, MSG_NOSIGNAL);
        if (n < 0 && errno == EINTR) {
            continue;
        }
        if (n <= 0) {
            // Commands are a few hundred bytes; a full socket means the helper is wedged.
            FCITX_WARN() << "lingxi: voice helper write failed: " << errno;
            stop();
            return false;
        }
        sent += static_cast<size_t>(n);
    }
    return true;
}

bool VoiceClient::readable() {
    char chunk[4096];
    for (;;) {
        const ssize_t n = read(fd_, chunk, sizeof chunk);
        if (n > 0) {
            buffer_.append(chunk, static_cast<size_t>(n));
            continue;
        }
        if (n < 0 && errno == EINTR) {
            continue;
        }
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            break;
        }
        stop(); // EOF or error: the helper is gone
        return true;
    }
    size_t start = 0;
    for (size_t end; (end = buffer_.find('\n', start)) != std::string::npos; start = end + 1) {
        if (auto event = json::parse(std::string_view(buffer_).substr(start, end - start))) {
            onEvent_(*event);
        } else {
            FCITX_WARN() << "lingxi: unreadable voice event";
        }
        if (fd_ < 0) {
            return true; // a handler stopped the helper
        }
    }
    buffer_.erase(0, start);
    if (buffer_.size() > MaxLine) {
        FCITX_WARN() << "lingxi: voice helper line too long";
        stop();
    }
    return true;
}

void VoiceClient::stop() {
    if (fd_ < 0) {
        return;
    }
    close(fd_);
    fd_ = -1;
    if (!reaped(pid_)) {
        zombies_.push_back(pid_);
    }
    pid_ = -1;
    if (io_) {
        io_->setEnabled(false);
        retired_ = std::move(io_);
    }
    onExit_();
}

} // namespace lingxi

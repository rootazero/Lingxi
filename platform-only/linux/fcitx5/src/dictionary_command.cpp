#include "dictionary_command.h"

#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>

#include <cerrno>

#include <fcitx-utils/log.h>

extern char **environ;

namespace lingxi {
namespace {

constexpr size_t MaxLine = 4096;

int wait(pid_t pid) {
    int status = -1;
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {
    }
    return status;
}

} // namespace

DictionaryCommand::DictionaryCommand(fcitx::EventLoop &loop, LineHandler onLine,
                                     ExitHandler onExit)
    : loop_(loop), onLine_(std::move(onLine)), onExit_(std::move(onExit)) {}

DictionaryCommand::~DictionaryCommand() {
    io_.reset();
    if (fd_ >= 0) {
        close(fd_);
    }
    if (pid_ > 0) {
        kill(pid_, SIGKILL);
        wait(pid_);
    }
}

bool DictionaryCommand::start(const std::string &program) {
    int ends[2];
    if (pid_ > 0 || pipe2(ends, O_CLOEXEC) != 0) {
        return false;
    }
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_adddup2(&actions, ends[1], STDOUT_FILENO);
    posix_spawn_file_actions_adddup2(&actions, ends[1], STDERR_FILENO);
    std::string update = "update";
    std::string unmetered = "--if-unmetered";
    char *argv[] = {const_cast<char *>(program.c_str()), update.data(), unmetered.data(), nullptr};
    pid_t pid = -1;
    const int rc = posix_spawnp(&pid, program.c_str(), &actions, nullptr, argv, environ);
    posix_spawn_file_actions_destroy(&actions);
    close(ends[1]);
    if (rc != 0) {
        FCITX_WARN() << "lingxi: cannot start " << program << ": " << rc;
        close(ends[0]);
        return false;
    }
    fcntl(ends[0], F_SETFL, fcntl(ends[0], F_GETFL) | O_NONBLOCK);
    pid_ = pid;
    fd_ = ends[0];
    buffer_.clear();
    io_ = loop_.addIOEvent(fd_, {fcitx::IOEventFlag::In, fcitx::IOEventFlag::Hup},
                           [this](fcitx::EventSourceIO *, int, fcitx::IOEventFlags) {
                               readable();
                               return true;
                           });
    return true;
}

void DictionaryCommand::readable() {
    char chunk[4096];
    bool ended = false;
    for (;;) {
        const ssize_t n = read(fd_, chunk, sizeof chunk);
        if (n > 0) {
            buffer_.append(chunk, static_cast<size_t>(n));
        } else if (n == 0 || (errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK)) {
            ended = true;
            break;
        } else if (errno != EINTR) {
            break;
        }
    }
    size_t start = 0;
    for (size_t end; (end = buffer_.find('\n', start)) != std::string::npos; start = end + 1) {
        onLine_(buffer_.substr(start, end - start));
    }
    buffer_.erase(0, start);
    if (buffer_.size() > MaxLine) {
        buffer_.clear();
    }
    if (ended) {
        finish();
    }
}

void DictionaryCommand::finish() {
    // Called from the event's own callback, so the event is only switched off here.
    io_->setEnabled(false);
    close(fd_);
    fd_ = -1;
    const int status = wait(pid_);
    pid_ = -1;
    onExit_(WIFEXITED(status) && WEXITSTATUS(status) == 0);
}

} // namespace lingxi

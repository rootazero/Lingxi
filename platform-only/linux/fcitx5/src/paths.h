// Resource locations under the XDG config root (docs/architecture/platform-boundary.md):
// one directory holds dictionaries, learning data and settings so it can be backed up whole.
#pragma once

#include <functional>
#include <optional>
#include <string>

namespace lingxi {

struct Paths {
    std::string root;
    std::string dictionaries; // dict, where lingxi-dict installs the official release
    std::string base;         // dict/base/base.lx, placed by hand, or LINGXI_DICT
    bool overridden = false;  // base comes from LINGXI_DICT
    std::string domain; // dict/extensions/domain.lx, used when present
    std::string learning;
    std::string auxiliaryTables; // dict/auxiliary/imported/tables
};

using Env = std::function<std::optional<std::string>(const char *)>;

// Returns nothing when neither XDG_CONFIG_HOME nor HOME is an absolute path; the core requires
// absolute paths and a relative guess would depend on the daemon's working directory.
inline std::optional<Paths> resolvePaths(const Env &env) {
    auto absolute = [&](const char *name) -> std::optional<std::string> {
        auto value = env(name);
        if (!value || value->empty() || value->front() != '/') {
            return std::nullopt;
        }
        return value;
    };
    std::string root;
    if (auto xdg = absolute("XDG_CONFIG_HOME")) {
        root = *xdg + "/lingxi";
    } else if (auto home = absolute("HOME")) {
        root = *home + "/.config/lingxi";
    } else {
        return std::nullopt;
    }
    Paths paths{root, root + "/dict", root + "/dict/base/base.lx", false, root + "/dict/extensions/domain.lx",
                root + "/learning", root + "/dict/auxiliary/imported/tables"};
    if (auto dict = absolute("LINGXI_DICT")) {
        paths.base = *dict;
        paths.overridden = true;
    }
    return paths;
}

} // namespace lingxi

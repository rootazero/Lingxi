#pragma once

#include <string_view>

namespace lingxi {

// RawConfig represents booleans as strings. Do not let a malformed partial
// update silently reset an option while the rest of the change is saved.
inline bool validEnabledValue(std::string_view value) {
    return value == "True" || value == "False";
}

// Never reload on failure: another writer may have replaced the file since
// the active settings were loaded. Only publish the candidate that was saved.
template <typename Config, typename Save, typename Publish>
bool saveConfig(const Config &candidate, Save save, Publish publish) {
    if (!save(candidate)) {
        return false;
    }
    publish(candidate);
    return true;
}

} // namespace lingxi

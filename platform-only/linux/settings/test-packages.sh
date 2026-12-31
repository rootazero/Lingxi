#!/bin/bash
# Audit the two produced packages without installing either of them.
set -euo pipefail
plugin=$1
settings=$2
[[ $(dpkg-deb -f "$plugin" Package) == lingxi-fcitx5 ]]
[[ $(dpkg-deb -f "$settings" Package) == lingxi-settings ]]
version=$(dpkg-deb -f "$plugin" Version)
[[ $(dpkg-deb -f "$settings" Version) == "$version" ]]
[[ $(dpkg-deb -f "$settings" Architecture) == "$(dpkg-deb -f "$plugin" Architecture)" ]]
plugin_deps=$(dpkg-deb -f "$plugin" Depends)
settings_deps=$(dpkg-deb -f "$settings" Depends)
[[ ! $plugin_deps =~ libgtk|nsh|lingxi-settings ]]
[[ $settings_deps == *"lingxi-fcitx5 (= $version)"* && $settings_deps == *"libgtk-4-1 (>= 4.14)"* ]]
plugin_files=$(dpkg-deb -c "$plugin")
settings_files=$(dpkg-deb -c "$settings")
[[ $plugin_files == *'/lingxi.so'* && $plugin_files != *'lingxi-settings'* ]]
[[ $settings_files != *'/lingxi.so'* && $settings_files != *'/lingxi.conf'* ]]
for file in usr/bin/lingxi-settings usr/libexec/lingxi-settings/lingxi-settings \
    usr/libexec/lingxi-settings/nsh/app.json usr/share/applications/lingxi-settings.desktop; do
    [[ $settings_files == *"./$file"* ]]
done

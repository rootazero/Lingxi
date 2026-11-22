# Windows package resources

Do not place dictionaries or supplemental word lists in the app's asset graph. The
release host reads the active dictionary installation from `dict` beside its
`config.json`. Only debug builds can fall back to `core/data/out` in the checkout.
See the [distribution rules](../../../docs/architecture/platform-boundary.md).

`nsh/desktop/scripts/stage-resources.ps1` removes outputs left by the former
resource bundling step. `nsh/desktop/scripts/build-windows.ps1` runs that cleanup,
validates the app, builds the installer, and checks that the package does not
contain dictionaries. It requires a published HTTPS `LINGXI_DICTIONARY_CHANNEL_URL`.

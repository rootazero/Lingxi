# Staged dictionary resources

The only dictionary sources are `core/data/out/base.lx` and `core/data/out/domain.lx`.
Do not generate, download, or maintain a second dictionary set for the Windows shell.

From the repository root, stage both official files and their manifest with:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File nsh/desktop/scripts/stage-resources.ps1
```

The script fails on missing or empty sources. It copies the files to
`resources/dictionaries/` and writes `resources/manifest.json` using temporary files in the
destination directories. The manifest has `base` and `domain` entries, each containing
`name`, `byteLength`, and a lowercase `sha256` computed from the staged bytes.

`App.tsx` imports both dictionary `?url` values and passes them to `createUserHost`; this keeps
the imports live so NSH writes real files to `nsh/assets/resources/dictionaries/` in the package.
The runtime opens those exe-adjacent files, not `asset:/` URLs. Release builds never fall back to
the checkout's `core/data/out`; only debug builds may use that development fallback.

Generated dictionaries and the manifest are intentionally ignored. Run the script again
whenever the official core outputs change; no hashes are hardcoded in the script.

For complete Rust/NSH validation followed by Windows packaging, run
`nsh/desktop/scripts/build-windows.ps1` instead. It invokes this staging script first and then
prints the verified package executable path.

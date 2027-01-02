# Windows NSH desktop

This is the NSH desktop app, not a system-wide Windows input method. It uses the shared Lingxi engine through `platform-only/windows` and opens Settings on startup. To try typing, open **窗口 → 输入预览** (or press `Ctrl+Shift+P` inside the app). It does not register a TSF input profile, appear in the Windows input method switcher, or accept input in other apps.

For the cross-platform boundary and target status, see [the platform architecture map](../../docs/architecture/platform-boundary.md), [the approved boundary design](../../docs/superpowers/specs/2026-11-13-nsh-cross-platform-ui-design.md), and [the validation report](../../docs/superpowers/verification/2026-11-13-nsh-cross-platform-ui.md). Windows owns the native lifecycle, `%APPDATA%` configuration and learning paths, packaged resource resolution, and FFI host lifetime. The shared TSX workbench consumes the stable `DesktopHost` value contract. Linux and Android remain design-defined and environment-blocked; this package does not claim either target.

## Prerequisites

- Windows and PowerShell 5.1 or later.
- Rust, Cargo, OpenSSL (`openssl.exe`, for the TLS test), and Inno Setup 6 (`ISCC.exe`) on `PATH`.
- NSH 0.12.0, matching the exact `nsh-core` and `nsh-base` versions in `nsh/desktop/Cargo.toml`. Check the selected executable with `nsh --version`. The build script finds `nsh` on `PATH`, then falls back to `%LOCALAPPDATA%\nsh\bin\nsh.exe`.
- Set `LINGXI_DICTIONARY_CHANNEL_URL` to the published HTTPS dictionary channel in the build shell. The packaged app downloads dictionaries independently on first use; the installer does not contain dictionaries.
- The official dictionaries at `core/data/out/base.lx` and `core/data/out/domain.lx` and the supplemental outputs needed by the tests. Generate missing outputs with the existing core workflow; these are development and test inputs only.

## System TSF candidate window

Select Lingxi with `Win+Space`. Right-click Lingxi’s input-mode indicator in the taskbar and choose **灵犀偏好设置…** to open settings or bring the existing window to the front. Left-clicking the indicator switches language mode. After an upgrade, save work and reopen any editor still using the previous TSF library.

The popup uses DirectWrite for text layout and Direct2D for drawing. On rendering failure it discards obsolete hit targets and measures again with GDI. The accessible name remains available to screen readers. In expanded horizontal mode, longer entries can span columns. Number labels follow the active row.

When the TSF input method is installed, its horizontal candidate window uses the configured width in device-independent pixels (DIP), capped by the target monitor's work area. The collapsed list is a single measured row: **每行候选上限** caps how many candidates fit rather than forcing that many to appear. Use `[` / `↓` or the expand control to show more rows; use `]` / `↑` or the collapse control to return to one row. In the expanded list, the displayed numbers and number-key selection apply to the active row only. `-` / `=` page through candidates when enabled in **翻页键**. Vertical layout uses one column, and **每页候选上限** caps the number of candidates per page. Both labels refer to the same stored setting, so switching orientation preserves the chosen value.

## Validation and packaging

The release workflow does not enforce locked dependency resolution. Both standalone Cargo locks (`platform-only/windows/Cargo.lock` and `nsh/desktop/Cargo.lock`) are ignored local files; the root `Cargo.lock` does not lock those workspaces. The exact NSH crate pins do not pin every transitive dependency or validate the NSH executable on `PATH`. This workflow is not a guarantee of identical dependency resolution or build bytes across machines.

From the repository root, run:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\nsh\desktop\scripts\build-windows.ps1
```

The script resolves the repository from its own location, so invoking it by absolute path works from any caller working directory. It fails on script errors and every nonzero external exit code, and runs these steps in order:

1. Validate the dictionary channel and build tools, then remove legacy bundled dictionary outputs.
2. Run `cargo test --release --manifest-path platform-only/windows/Cargo.toml`.
3. Run `nsh check` from `nsh/desktop`.
4. Run `nsh test` from `nsh/desktop`.
5. Run `nsh package --target windows` from `nsh/desktop` to generate the portable directory, ZIP, and Inno Setup recipe. Discard NSH's default per-user installer.
6. Reject bundled dictionary data, configure the Windows install-scope chooser, and compile a fresh `nsh/desktop/.nsh/out/lingxi-setup.exe` before reporting success.

The interactive installer defaults to **all users** (`%ProgramFiles%\lingxi`, elevation required) and offers **current user** (`%LOCALAPPDATA%\Programs\lingxi` by default, no elevation). For an existing Lingxi installation, run the new installer and select the same scope and directory; do not uninstall first. Cross-scope upgrades are not supported. Neither mode moves configuration, learning data, or dictionaries out of the current user's `%APPDATA%\Lingxi`. The separate legacy diagnostic `lingxi-desktop` build is not an upgrade target. The script prints the installer and portable executable paths; it does not sign the installer.

Without `-SignedTsfPayload` the build warns that the installer lacks the Lingxi system keyboard. Such an installer refuses to upgrade an installation that has the keyboard and says so; do not hand it to users who installed for all users.

The **all-users** upgrade requires a signed TSF payload. Build it from the same checkout into a new directory using an x64 Visual Studio Developer shell with the Windows SDK installed:

```powershell
.\nsh\desktop\scripts\build-windows-tsf-payload.ps1 -OutputDirectory C:\Temp\lingxi-tsf-new
```

The script uses the TSF lockfile and a private Cargo target directory. Until Lingxi has a publicly trusted signing certificate, follow [the current standard procedure](#current-standard-self-signed-installer). In both signing workflows, sign `lingxi_windows_tsf.dll` and `lingxi-tsf-register.exe` in the reported `payload` directory in place with the same signer. Never substitute previously signed binaries. Generate the installer manifest **after** signing the payload, and verify the hashes of the embedded files against that manifest.

### Release installer: no manual certificate import

This workflow applies once Lingxi has a publicly trusted signing certificate. Update this README when that happens: the self-signed procedure below then stops being the standard one.

Use a publicly trusted Windows Authenticode signer (for example, [Microsoft Artifact Signing Public Trust](https://learn.microsoft.com/azure/artifact-signing/concept-trust-models)) and an RFC 3161 timestamp. Sign and timestamp both TSF payload files before running `build-windows.ps1 -SignedTsfPayload C:\Temp\lingxi-tsf-new\payload` with the published HTTPS dictionary channel. Sign and timestamp `lingxi-setup.exe` **after** its final compilation; signing Setup alone does not make the files it embeds trusted.

Before calling the package release-ready, run `signtool verify /pa /tw /v` on Setup and on both TSF files extracted from Setup. Require exit code 0 and a valid timestamp for each. Record the final signed Setup hash and test an all-users install on a representative clean Windows account or machine **without** importing a Lingxi or QA root. Confirm that Setup's signature preflight and TSF activation both pass. If the public signer, dictionary channel, or clean-target verification is missing, do not promote a local package to a release.

### Current standard: self-signed installer

There is no publicly trusted signing certificate yet, so this is the standard way to build and install the all-users version during development. It was used on 2026-12-28 to upgrade an all-users 1.0.0 installation to 26.12.27 (`2132ec1d`). The package is for our own machines only; never publish it or hand it to other users.

Rules that hold for every run:

- Build and test on the test machine first. Install on a machine in daily use only after its owner approves this exact certificate, identified by its thumbprint. An approval does not carry over to another certificate.
- Trust the certificate only in `Cert:\CurrentUser\Root`, only while it is needed. Never add it to the machine store and never change Windows security policy.
- Keep the private key on the build machine. It is not exportable and is deleted after the build.
- Cloned virtual machines can share a host name. Before changing anything over SSH, check `(Get-CimInstance Win32_ComputerSystemProduct).UUID`.

#### 1. Build and sign

The standard build runs on GitHub: follow [the App build steps](../../distribution/app-release.md), download the `windows-x64-selfsigned` artifact and continue with [step 2](#2-try-the-upgrade-on-the-test-machine). Its folder has the same layout as `$qa` below, the run summary shows the certificate thumbprint, and the private key is discarded with the runner. Build by hand as follows only when GitHub is unavailable.

The default tests leave Explorer closed. See [Explorer acceptance on Windows](#explorer-acceptance-on-windows) for the optional interactive check. In an x64 Visual Studio Developer PowerShell, from the repository root, choose a new output directory and build the payload:

```powershell
$version = '26.12.27'   # the version in nsh/desktop/nsh.json
$out = 'C:\Temp\lingxi-tsf-new'
$qa = "C:\Temp\lingxi-local-qa-$(git rev-parse --short=8 HEAD)"
.\nsh\desktop\scripts\build-windows-tsf-payload.ps1 -OutputDirectory $out
```

Create a certificate that expires after 14 days and sign both payload files with it:

```powershell
$files = 'lingxi_windows_tsf.dll', 'lingxi-tsf-register.exe'
$null = New-Item -ItemType Directory $qa
$cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject "CN=Lingxi local QA $version" `
    -CertStoreLocation Cert:\CurrentUser\My -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA256 `
    -KeyExportPolicy NonExportable -NotAfter (Get-Date).AddDays(14)
$null = Export-Certificate -Cert $cert -FilePath "$qa\lingxi-local-qa.cer"
foreach ($f in $files) { $null = Set-AuthenticodeSignature "$out\payload\$f" $cert -HashAlgorithm SHA256 }
$cert.Thumbprint
```

The build accepts the payload only when both signatures are `Valid`, so trust the certificate on the build machine. Compare the thumbprint in the Windows warning with the one printed above before choosing **Yes**:

```powershell
certutil.exe -user -addstore Root "$qa\lingxi-local-qa.cer"
foreach ($f in $files) { (Get-AuthenticodeSignature "$out\payload\$f").Status }   # Valid, twice
```

Build Setup. This runs all tests and can take more than an hour, so do not put a short time limit on it:

```powershell
$env:LINGXI_DICTIONARY_CHANNEL_URL = 'https://raw.githubusercontent.com/rootazero/Lingxi/dictionary-channel/channels/stable.json'
.\nsh\desktop\scripts\build-windows.ps1 -SignedTsfPayload "$out\payload"
```

The last line must be `System keyboard: included, signed by <thumbprint>`. A warning that the installer lacks the system keyboard means the package cannot upgrade an all-users installation; do not hand it over.

Collect the package and record its hashes:

```powershell
Copy-Item .\nsh\desktop\.nsh\out\lingxi-setup.exe "$qa\lingxi-local-qa-setup.exe"
Copy-Item "$out\payload" "$qa\payload" -Recurse
$hashes = foreach ($f in 'lingxi-local-qa-setup.exe', 'lingxi-local-qa.cer', "payload\$($files[0])", "payload\$($files[1])") {
    [pscustomobject]@{ Name = $f; Hash = (Get-FileHash "$qa\$f").Hash }
}
$hashes | Export-Csv "$qa\hashes.csv" -NoTypeInformation
$hashes | Format-List
```

Keep the printed hashes and thumbprint outside the package folder as well, for example in the handoff message.

#### 2. Try the upgrade on the test machine

A fresh install is not enough: a package without the system keyboard installs cleanly and fails only when it upgrades. Install the previous version for all users on a clean test machine. Record the registered TSF DLL path and hash, and create test settings and learning data. Start Lingxi and leave it running during [step 3](#3-install). For 26.12.28, verify that the process is alive even though the settings window is hidden. Check that:

- the old process exits normally, Setup exits with code 0, and the log shows successful `begin`, `verify` and `commit` operations without a leftover recovery directory;
- the registered DLL matches the signed payload by hash and the input method appears once;
- the new version shows “灵犀偏好设置”, the preview opens from the menu and with `Ctrl+Shift+P`, and closing settings ends the app;
- `%APPDATA%\Lingxi` is unchanged by Setup, and the app opens the existing dictionaries without an error;
- typing in Notepad works, including an auxiliary code when that changed. The candidate window appears only in a connected, unlocked desktop session, so keep the remote desktop window open.

Afterwards uninstall the test version. Once the package is built and tested, delete the certificate and its key from the build machine:

```powershell
certutil.exe -user -delstore Root $cert.Thumbprint
Remove-Item "Cert:\CurrentUser\My\$($cert.Thumbprint)" -DeleteKey
```

#### 3. Install

Copy the whole package folder to the target machine. For a routine install, quit Lingxi. For the running upgrade test in step 2, leave it open. Open a normal PowerShell window, **not** as administrator, under the account that uses Lingxi. Enter the approved thumbprint and check the package. Any error means stop:

```powershell
$qa = "$HOME\Desktop\lingxi-local-qa-2132ec1d"
$thumb = '<approved thumbprint>'
$payload = "$qa\payload\lingxi_windows_tsf.dll", "$qa\payload\lingxi-tsf-register.exe"
foreach ($h in Import-Csv "$qa\hashes.csv") { if ((Get-FileHash "$qa\$($h.Name)").Hash -ne $h.Hash) { throw "Changed file: $($h.Name)" } }
$cer = New-Object Security.Cryptography.X509Certificates.X509Certificate2 "$qa\lingxi-local-qa.cer"
$now = Get-Date
if ($cer.Thumbprint -ne $thumb -or $now -lt $cer.NotBefore -or $now -ge $cer.NotAfter) { throw 'Wrong certificate or outside validity period' }
if (Test-Path "Cert:\CurrentUser\Root\$thumb") { throw 'Already trusted. Stop and preserve the existing trust.' }
foreach ($f in $payload) { if ((Get-AuthenticodeSignature $f).SignerCertificate.Thumbprint -ne $thumb) { throw "Wrong signer: $f" } }
'Package verified'
```

Also compare the Setup hash with the one in the handoff message. Trust the certificate, checking the thumbprint in the warning before choosing **Yes**. Both files must then be `Valid`; otherwise skip Setup and go to the removal step:

```powershell
certutil.exe -user -addstore Root "$qa\lingxi-local-qa.cer"
foreach ($f in $payload) { (Get-AuthenticodeSignature $f).Status }   # Valid, twice
```

Run Setup and approve the administrator prompt:

```powershell
$setup = Start-Process "$qa\lingxi-local-qa-setup.exe" -ArgumentList '/ALLUSERS', "/LOG=`"$qa\setup.log`"" -PassThru
$setup.WaitForExit()
"Setup exit code: $($setup.ExitCode)"   # 0
```

Do not use `Start-Process -Wait`: it also waits for the Lingxi app that Setup opens at the end, so the next step would not run until that app is closed. For an unattended install add `/VERYSILENT /SUPPRESSMSGBOXES /NORESTART`, and always name the scope: without `/ALLUSERS` or `/CURRENTUSER`, Setup installs for all users.

**Remove only the trust added in this step, whether Setup succeeded, failed or was cancelled**, and choose **Yes** when Windows asks. The last line must be `False`:

```powershell
certutil.exe -user -delstore Root $thumb
Test-Path "Cert:\CurrentUser\Root\$thumb"   # False
```

Check the result. Expect the new version and `True`:

```powershell
(Get-ItemProperty 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\dev.nsh.lingxi.desktop_is1').DisplayVersion
$dll = (Get-Item 'HKLM:\Software\Classes\CLSID\{E5E8DD65-01DD-4282-8054-986A076CDDA8}\InprocServer32').GetValue('')
(Get-FileHash $dll).Hash -eq (Get-FileHash $payload[0]).Hash
```

Apps that were already open keep the old keyboard until they are restarted or you sign out.

#### When Setup refuses

| Message | Cause | What to do |
| --- | --- | --- |
| `This Setup does not include the Lingxi system keyboard …` | The package was built without `-SignedTsfPayload` | Rebuild from step 1 |
| `Setup could not verify ownership …` | Packages built before `2132ec1d` also show this when they lack the system keyboard; otherwise the existing registration does not match the installation | Check the build output first, then inspect the registration. Do not uninstall |
| `Lingxi is already installed for a different scope …` | The chosen scope differs from the existing one | Restart Setup with the existing scope |
| `A Lingxi file that Setup must replace is in use …` | Setup asks a running Lingxi to save and exit by itself. Another program holds the file, or Lingxi did not exit; packages up to 26.12.28 never ask it, and 26.12.27 and 26.12.28 run without a visible window | Close the program that the Setup log names. For an invisible Lingxi, end `lingxi.exe` in Task Manager. Then retry |

**If Setup says “Windows does not trust the Lingxi keyboard signature, or could not verify it,”** cancel Setup. Check `Get-AuthenticodeSignature` for **both** embedded files under the installing account. Reopening a QA executable after its temporary trust was removed is expected to fail: the embedded signatures are still present but the signing chain is no longer trusted. To test again, start a new scoped QA run, or use a publicly trusted release installer. Do not weaken or skip the signature check, change scopes to avoid it, or uninstall a working copy. A preflight rejection does not change application files.

All-users Setup registers the new DLL at a new path without changing your Lingxi entry or default input method. Processes that have already loaded the old DLL can keep it mapped; Setup does not close those apps, sign you out, or restart Windows. When a process activates Lingxi without a cached binding, Windows can load the newly registered DLL. A scheduled task runs on startup and login and removes retired copies only after Windows releases them.

If another file must be replaced and is in use, close the application holding that file and retry. If Setup reports an incomplete upgrade that needs recovery, keep the recovery folder and Setup log; do not uninstall, retry, or delete either DLL before investigating. See [side-by-side upgrade verification](../../docs/superpowers/verification/2026-11-23-windows-tsf-side-by-side-upgrade-local.md) for coverage and limits.

## Development run

From the repository root:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\nsh\desktop\scripts\stage-resources.ps1
Set-Location nsh\desktop
nsh run
```

If `nsh` is not on `PATH`, use `& "$env:LOCALAPPDATA\nsh\bin\nsh.exe" run` instead. Development resolves the official core dictionaries directly. Packaged builds resolve independently installed dictionaries from the configuration directory's `dict` folder; see the [distribution rules](../../docs/architecture/platform-boundary.md).

## Candidate keyboard acceptance on Windows

Use a disposable checkout with isolated application data and the development dictionaries staged.
Run `nsh test --offline` from `nsh/desktop` for the default suite. It tests the controlled
input events and verifies that a background window can still commit a local candidate.
Keep this original PowerShell run as a simulator control. Its keyboard case rejects
fallback. On NSH 0.12.0 a synthetic key can return without a Win32 keyboard
message. For actual native capture, use [the independent tests below](#independent-delivery-and-readback-on-windows-test).
Record the control separately from headless results. This check does not open Explorer.

```powershell
$test = "Foreground-$([guid]::NewGuid().ToString('N')).test.tsx"
Copy-Item -LiteralPath Keyboard.acceptance.tsx -Destination $test -ErrorAction Stop
try {
    nsh test --offline --target windows --foreground NativeUi.test.tsx $test
    if ($LASTEXITCODE -ne 0) { throw "Foreground keyboard acceptance failed" }
} finally {
    Remove-Item -LiteralPath $test
}
```

### Independent delivery and readback on Windows-test

2027-01-02 revision. See the [results and limits](../../docs/eval/2027-01-02-windows-foreground.md).
From the development worktree run `bash nsh/desktop/scripts/tests/foreground-pack.sh /path/to/main`.
The printed private directory contains the committed sources and five test resources
in `src.tar`, a per-file manifest, a two-line run ID and commit marker, and SHA-256 checksums.
Transfer only these four files to a fresh directory with the same random name on
the verified Windows-test VM. Compare the checksum file with the original, verify
the three hashes before extraction, and run `tar.exe -xf src.tar` there. Keep the
archive private and delete it after use. Never stage it in Git or package it with the app.

Use ordinary PowerShell 7 in that directory. Pre-stage the pinned Windows x64 NSH
0.12.0 executable at `tools\nsh\bin\nsh.exe` and an offline Cargo cache at `cargo`,
including the generated workspace's target dependencies. Keep the installed
Rust toolchain available via PATH and RUSTUP_HOME. Set the temporary directory
before running the script self-tests. Each phase runs in a fresh process.

```powershell
$root = $PWD.Path
$id = (Get-Content .\origin.txt)[0]
$scripts = "$root\nsh\desktop\scripts\tests"
$env:TEMP = $env:TMP = [IO.Directory]::CreateDirectory("$root\tmp").FullName
function Invoke-PreviewTest([string]$script, [string[]]$options) {
    & pwsh.exe -NoProfile -NonInteractive -File "$scripts\$script.ps1" @options
    if ($LASTEXITCODE -ne 0) { throw "$script failed, inspect the phase log" }
}
Invoke-PreviewTest foreground.tests @()
$run = @('-Root',$root,'-RunId',$id)
```

The original development build hit the existing load deadlines on this VM.
For the measured rerun, apply the following only to the disposable
Cargo home before starting Default. Keep it unchanged through all phases.
Allow for a cold rebuild. This keeps all test cases, checks and timeouts.

```powershell
$config = Join-Path $root 'cargo\config.toml'
if (Test-Path $config) { throw 'Start with a fresh test cache configuration' }
'dict','format','engine','ffi','sha2','pinyin','lm','learning','lingxi-dictionaries','lingxi-windows' |
    ForEach-Object { "[profile.dev.package.$_]"; 'opt-level = 3' } |
    Set-Content -LiteralPath $config
```

```powershell
Invoke-PreviewTest foreground ($run + @('-Phase','Default'))
Invoke-PreviewTest foreground ($run + @('-Phase','Headless'))
Invoke-PreviewTest foreground-observe ($run + @('-Mode','Background'))
```

Use a dedicated, active, unlocked test desktop with Caps Lock off and no held
keys. The driver checks a stable US or Simplified Chinese layout (04090409 or
08040804) and verifies the sample's virtual keys and slash scan code before
delivery. It never changes the layout. IME interception fails the message checks.
Record the client size, DPI and zoom. Start each command below separately from a
visible, ordinary PowerShell window. The starter must acquire foreground normally.
Keep the desktop idle and exclusive. A hidden task can show a window without
activating it. Neither the starter nor the driver forces activation.

```powershell
# Diagnostic controls. Retain both logs and exit codes, including failures.
Invoke-PreviewTest foreground-launch ($run + @('-Mode','Foreground'))
Invoke-PreviewTest foreground-launch ($run + @('-Mode','Simulator'))

# Independent delivery, then the complete native suite with verified preview keys.
1..3 | ForEach-Object {
    Invoke-PreviewTest foreground-launch ($run + @('-Mode','Independent'))
}
Invoke-PreviewTest foreground-launch ($run + @('-Mode','Verified'))
```

Foreground runs the unmodified NSH tests. Simulator records the simulator's
calls and the first focus loss in a disposable copy. Verified runs the same
NativeUi and Keyboard cases with the same assertions, replacing preview key
delivery only. Setup shortcuts remain NSH actions. Independent additionally
checks real history after reopening, repeat counts, rapid input and marked
candidates. Only the latter two modes use SendInput. A control failure must
remain visible alongside the corresponding verified result.

Run serially. The observer instruments only the checked disposable copy, records
the fixed sample in per-run logs and traces, then restores the sources. Discard
an interrupted copy. After three successful independent runs repeat Default,
Headless and Foreground. Retain sanitized evidence before removing the marked
test directory and its temporary processes and tasks.

## Explorer acceptance on Windows

Daily NSH tests use the settings fixture to record the requested target. The Rust test
`preferences_location_dispatch_validates_paths_and_propagates_opener_result` checks real
paths and error propagation with a recording opener. Neither test launches Explorer.

Only for an explicit interactive check, use a disposable checkout with the development
dictionaries staged. From `nsh/desktop`, run the following in PowerShell. This opens
Explorer to the fixture's configuration file and data directory. Close only those
windows and discard the disposable checkout after inspection. Never stage the interactive
cases in a tree used for unattended testing.

```powershell
$test = "Explorer-$([guid]::NewGuid().ToString('N')).test.tsx"
Copy-Item -LiteralPath Explorer.acceptance.tsx -Destination $test -ErrorAction Stop
try {
    nsh test --offline $test
    if ($LASTEXITCODE -ne 0) { throw "Explorer acceptance failed" }
} finally {
    Remove-Item -LiteralPath $test
}
```

## Isolated APPDATA testing

Launch the packaged exe with an override on the child process only. From the repository root:

```powershell
$proofExe = (Resolve-Path '.\nsh\desktop\.nsh\out\lingxi\lingxi.exe').Path
$proofData = Join-Path $env:TEMP ('lingxi-nsh-proof-' + [Guid]::NewGuid().ToString('N'))
$start = New-Object System.Diagnostics.ProcessStartInfo
$start.FileName = $proofExe
$start.WorkingDirectory = Split-Path -Parent $proofExe
$start.UseShellExecute = $false
$start.EnvironmentVariables['APPDATA'] = $proofData
$ownedProcess = [System.Diagnostics.Process]::Start($start)
```

Close the launched app when finished. The parent environment and real user configuration are unchanged.

## Configuration

The user configuration is `%APPDATA%\Lingxi\config.json`; learning data is stored beside it in `%APPDATA%\Lingxi\learning`. Prefer the Preferences UI for edits. The on-disk JSON uses the following fields and defaults (all fuzzy flags default to `false`):

```json
{
  "version": 1,
  "inputScheme": "quanpin",
  "jianpinEnabled": true,
  "page_size": 8,
  "selection_threshold": 2,
  "learning_paused": false,
  "english_candidates_enabled": true,
  "emoji_candidates_enabled": true,
  "showPinyinInCandidates": false,
  "candidateOrientation": "horizontal",
  "candidateHorizontalWidth": 398,
  "fuzzy_z_zh": false,
  "fuzzy_c_ch": false,
  "fuzzy_s_sh": false,
  "fuzzy_n_l": false,
  "fuzzy_f_h": false,
  "fuzzy_r_l": false,
  "fuzzy_an_ang": false,
  "fuzzy_en_eng": false,
  "fuzzy_in_ing": false,
  "fuzzy_ian_iang": false,
  "fuzzy_uan_uang": false
}
```

A missing file uses defaults. Invalid JSON is reported in the UI rather than silently replaced. Page size is clamped to 5–8 and horizontal candidate width to 280–800 when loaded.

## Official resource preparation and staging

`nsh/desktop/scripts/prepare-supplemental-resources.ps1` needs local Git caches at `core/data/raw/esdb/.git` and `core/data/raw/typos/.git` with the committed blobs at the revisions in `core/tools/corpus/sources.toml`. Use a Git version that supports `--no-lazy-fetch`. Preparation does not fetch Git objects, check out a revision or trust archives or working-tree files. It checks SHA256 on the exact blob bytes and the five CSpell and three Unicode inputs in a new input directory under `LX_TASK1_EVIDENCE_ROOT`. Extra CSpell files in the cache are not staged. Without `-Offline`, absent CSpell/Unicode files can be downloaded into that directory and verified; existing raw caches are never written or repaired.

For offline generation, use `-Offline -PythonPath <existing-corpus-python.exe>` with an existing Python environment that can run `corpus.cli`. The default offline executable is `core/tools/corpus/.venv/Scripts/python.exe`; offline mode does not run `uv` or provision Python. The preparation command writes to `core/data/out` in its own repository. To test without touching those outputs, run `nsh/desktop/scripts/tests/prepare-supplemental-resources.test.ps1 -EvidenceRoot <external-directory> -PythonPath <existing-corpus-python.exe>` with the official caches present. The test copies its inputs to a fresh external directory and retains the results there.

`nsh/desktop/scripts/stage-resources.ps1` copies `core/data/out/base.lx`, `domain.lx`, `english-words.tsv` and `emoji-annotations.tsv` into `nsh/desktop/resources/dictionaries/`, copies both NOTICE files into `resources/`, and writes `resources/manifest.json` with byte lengths and lowercase SHA256 hashes. `App.tsx` retains the resource, NOTICE and manifest `?url` imports so NSH includes them in `nsh/assets/resources/`; the build script checks that all are packaged. Runtime package admission hashes actual dictionary bytes against the manifest before engine admission, with strict base/domain errors and independent optional-source status/reasons. This adds startup I/O and no hashing to the key path. Generated assets and the manifest are ignored and must not be committed. The build script reruns staging on every invocation; rerun staging alone whenever official outputs change. See `nsh/desktop/resources/README.md` for the staging command.

## Modes and platform keys verification (2026-11-14)

The current Task 4 release evidence is recorded in the [modes and platform keys verification](../../docs/superpowers/verification/2026-11-14-nsh-modes-keys.md). It uses the package from source HEAD `b144a0227c3f5120a2e59a05ecabe3911bc72d04`: EXE **66,254,336 bytes**, SHA-256 `969f94c5f1968c53e8688baf5a50e7614402aeb74609dc97155364c256074bbe`; UI bundle `nsh/bundle.nshc` **35,073 bytes**, SHA-256 `26b0d42f3bc1b94e240df4d8b9e1d6f83185d7209b5de76a69f007f38a4602bb`; ZIP **76,490,696 bytes**, SHA-256 `0e0a85034192cb84413b2c17eb0b660160757db86d9ff299dd1a97f87d65a0ff`. The 11 ZIP payloads were hash-checked against the package identity record at `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-package-identity.json`.

The canonical evidence reused without a source change is Windows cargo **91/91 passed**, NSH check passed, NSH **88/88 passed**, and release `l1_perf` with 201 samples: P50 **1.207300 ms**, P95 **1.358200 ms**, P99 **1.808400 ms**, max **1.882100 ms**. These host-path timings exclude NSH rendering. Current native release controls passed 6/6, and the bounded modes probe passed 6/6 limited observable cases. The current release also measured owned-HWND client rectangles of **2000×1600** and **1280×1600** at 192 DPI for logical 1000×800 and 640×800 windows. ChineseInput Preferences operated all four mode-switch choices, both Chinese and English punctuation widths, and smart punctuation; restart/reload, foreign-sentinel retention, wrong-typed config, and isolated save/read failure were recorded.

The current packaged UI entry is `nsh/desktop/App.tsx`; `nsh/desktop/Preferences.tsx` exposes the four mode/punctuation settings in the ChineseInput category. This corrects the earlier partial evidence's UI-absence statement. The current evidence uses child-only `APPDATA`, owned HWND verification, UI Automation, and explicitly labeled synthetic `SendKeys`/Win32 key input. It does not claim physical keyboard F completion.

Phase B is deliberately incomplete. The active thread remained HKL `0x8040804`; read-only HKLM inspection found registered `00000409` `KBDUS.DLL` and `00000407` `KBDGR.DLL`, but no layout activation was attempted. Microsoft documents that `LoadKeyboardLayoutW` loads an input locale for the entire system on Windows 8 and later, and `KLF_ACTIVATE` loads/activates it system-wide; `ActivateKeyboardLayout` requires an already loaded HKL. See [LoadKeyboardLayoutW](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-loadkeyboardlayoutw) and [ActivateKeyboardLayout](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-activatekeyboardlayout). Registration means the layouts are available in the registry, not loaded or active; the alternate-layout gate is **BLOCKED/INCOMPLETE**. The historical renderer pixel P95 values **63.6063 / 33.0539 / 32.2648 ms** remain above the **≤20 ms** target. Physical keyboard F, full Preferences Tab/Space/Enter acceptance, macOS C–F, and startup I/O remain future or unavailable gates.

### Round-3 I3/I4 follow-up (2026-11-15)

The round-3 authoritative record is `.superpowers/sdd/2026-11-14-nsh-modes-keys/task-4-agent-output.60df7d7e.cde729d6.ab7eb340.7fedc08e.md`. The corrected platform-key helper used actual Workbench mode buttons and live mode assertions before each case. It passed 6/8 bounded synthetic cases: Shift symbol/repeat, disabled switch, Xiaohe raw `nihc`, Preferences cycles, and orderly close. Configured Control-alone reaches English, but raw Ctrl+A still composes `a` in Chinese; configured CapsLock does not flip the live mode. An external production-component fixture rebuilt and ran with the current `window_input.rs`; it recorded existing owned-renderer Caps/ctrl/alt payload facts, but the intended new Control/Caps marker was absent, so the host-policy trace remains unresolved.

The corrected punctuation helper stopped at its required first ordinary-`n` setup after explicit Chinese mode: the UI still showed Chinese fullwidth mode but no encoding or submitted output. It did not promote any matrix case. Both I3 failures, the I4 setup failure, and the exact helper exits are retained in the detailed report. The round-2 records remain immutable. No product source changed, so canonical suites and package/perf evidence remain the previously recorded reused results. Task 4 stays incomplete at the alternate-layout, physical F, accessibility, pixel, startup, unknown/dead/IME, modifier, and full punctuation gates.

## English and Emoji verification (2026-11-14)

The current milestone-A Task4 formal-package proof is complete, pending parent review. Canonical Windows all-targets passed **73 tests (3 + 13 + 21 + 19 + 17)**; the existing release build, NSH check and **69/69 NSH tests** exited 0. The native contract is **3**. See the [English/Emoji verification](../../docs/superpowers/verification/2026-11-14-nsh-english-emoji.md) for source provenance, complete identities, exact commands, current native captures and excluded harness attempts.

The current package was built from `3557bd84cf91223a3847b44c64b181ac0bf6db51`. EXE: **66,098,176 bytes**, SHA-256 `73e91ba191abb8f1dec80a049512ff4aaea5f190c0a1c9ffec76da93ffc1f251`. ZIP: **76,418,031 bytes**, SHA-256 `6bf4cb804df1e66d3cc32e9acd3d0600560a5ed25ef53d40ec018206b6d7758c`. `task4-package-identity-v5.json` under `C:/Temp/lingxi-nsh-english-emoji-20261114/` verifies four dictionaries, both NOTICEs and the packaged manifest against staged files and ZIP entries. The native EXE is unchanged from the prior Rust-equivalent package; the separate UI bundle and fresh ZIP carry the controller correction and are additionally hashed/bound in `task4-package-payload-identity-v5.json` and `task4-native-package-bindings-v5.json`. Formal English has **187,093 entries / 10,464,985 bytes**; Emoji has **8,794 entries / 133,838 bytes**. Official base/domain hashes remain unchanged.

Five current native runs provide **60 bounded screenshots across six owned launches** at 192 DPI. Real `hello → hello`, `applic → application` and `nihao → 👋` display/select correctly; a separate real-host helper proves English kind 1 **with flag 1** and Emoji kind 5. Independent source disable, missing/malformed/hash-mismatched optional package resources, active pending/latest-pair application and one-shot commit pass. A real threshold 2→1 transition produces provisional then established learning, preserves it across source host replacement without replaying an old commit or losing a new one, and retains actual candidate order after reload/restart. Logical clients 1000×800 and 640×800 measured 2000×1600 and 1280×1600 physical pixels on the current 3024×1898 desktop; real long-error text wraps at both widths. Child-only APPDATA and owned-window UIA/SendKeys were used throughout.

Current direct-host release timing has 201 samples: P50 **1.228000 ms**, P95 **1.402700 ms**, P99 **2.083700 ms**, max **2.130700 ms**; NSH rendering is excluded. Historical first-pixel P95 **63.6063 / 33.0539 / 32.2648 ms**, `external_boundary_confirmed`, and the **unmet ≤20 ms gate** remain unchanged. Native Preferences Tab/Space/Enter remains intentionally **OPEN until final milestone F**; this UIA/composition proof does not close that gate. Milestones B–F and whole-milestone acceptance remain with the parent.

## Historical validation evidence

Historical foundation evidence (the smoke and package checks below predate the settings-parity package):

- Rust tests: **1 + 9 + 15 + 7 passed** (library, config, host L1, resources); NSH tests: **52/52 passed**. `nsh check` passed.
- A real native Windows Workbench smoke test typed `nihao`, produced real candidates, paged with `=`/`-`, and committed `你好` with digit `1`.
- The production directory package and ZIP were built. The directory was copied to `C:\Temp\lingxi-independent`, launched from a neutral working directory with isolated `APPDATA`, and committed `你好` from the real 600,000-entry dictionary. Packaged base/domain SHA256 values matched `core/data/out`; no checkout fallback was needed.
- With packaged dictionaries removed, release displayed a missing-`base.lx` resource error instead of using development files. With malformed isolated `config.json`, release displayed the JSON error and left the file SHA256 unchanged.
- Windows UI Automation invoked the real Preferences controls (coordinate mouse injection was not reliable). The app saved `xiaohe`, page size 6, vertical candidates and pinyin assistance; after restart UI Automation read all four values back. Real `nihc` input showed decoded composition `nihao`; commit records preserve the raw `nihc` input semantics, while vertical candidates included `你好`.

Earlier settings-parity verification: **41 Rust tests passed (2 + 11 + 21 + 7), 64/64 NSH tests passed, `nsh check` and the build exited 0; the mandatory Windows Preferences keyboard gate remained blocked.** See the [2026-11-14 settings-parity verification](../../docs/superpowers/verification/2026-11-14-nsh-macos-settings-parity.md) for that package's evidence and remaining gate.

### Historical settings parity verification (2026-11-14)

Task 4 fix round 3 updates the rebuilt Windows release package record with machine-verified evidence-integrity artifacts. Status is **in progress**: package, settings, resource, paging, composition, layout and persistence-error gates pass, while the mandatory native Windows Preferences keyboard gate remains blocked by the installed NSH runtime. The native contract version is **2**. Preferences exposes the fixed categories, in order: `general`, `candidateWindow`, `chineseInput`, `fuzzy`, `dictionary`. The disk field is `selection_threshold`, default `1`, with accepted values `1` through `4`.

The package was rebuilt from source `68790bf92a8c8dcb4f85b0f90447bb10e9e02214` with `nsh/desktop/scripts/build-windows.ps1`; the build, absolute `nsh check`, and absolute `nsh test` all exited 0. The canonical NSH result is **64 tests: 64 passed, 0 failed**. The packaged executable is 66,035,200 bytes, SHA-256 `9cbf4fa3d2341a54b9dd904256fa93e961c37b7e2c06a276780ed8ce5bb1efa1`; the ZIP is 75,036,269 bytes, SHA-256 `be99e337a8b47ca532bd073927bfd0ca865143f408309dce990625780f11a605`. Packaged `base.lx` and `domain.lx` still match the official `core/data/out` files byte-for-byte: 53,270,120 / `3173ba4357952efecde6449453df1988cf63fef472779905c821f1c8f5ed4eef` and 38,329,568 / `f691f2eb7910d5e04130bca72ff517a1264a5eff40a06e2230067b330f3066c0`.

The new direct-host release example reported 201 samples: P50 **1.3748 ms**, P95 **1.7022 ms**, P99 **2.1565 ms**, max **2.3792 ms**, excluding NSH rendering. The canonical Rust source result is the Task4A run of **41 passed** in `task4a-cargo-all-targets.log`; no Rust source changed after that run. The round3 package-identity readback is machine-generated at `C:/Temp/lingxi-nsh-settings-parity-20261114/task4-round3-package-identity.json`; hash and size lines are in `task4-postfix-package-hashes-sha256.txt` and `task4-postfix-package-sizes.txt`. Every round3 native JSON record embeds the current executable identity before launch.

Every round3 native launch used `System.Diagnostics.ProcessStartInfo` with `UseShellExecute = false` and a fresh child-only `APPDATA` directory. Screenshots were bounded to the owned HWND. The per-monitor-V2 measurement thread used 192 DPI and restored its prior context in `finally`. Fresh five-page captures are in `task4-round3-native-corrected.json`, with ten screenshots under `screenshots/round3-corrected-*`; requested logical clients 1000×800 and 640×800 measured 2000×1600 and 1280×1600 physical pixels. The wide layout uses left navigation; the narrow layout uses compact top navigation, and candidate controls remain visible.

The round3 Preferences probe used `round3-postfix-appdata`, opened all five categories, applied `selection_threshold` 1, 2, 3 and 4, reloaded with 4 visible, and restarted with the same isolated APPDATA with 4 still visible. Its complete transition record is `task4-round3-native-preferences.json`, with five `screenshots/round3-native-*` captures. A fresh typed-invalid configuration probe against the same executable is `task4-round3-native-invalid-config.json` with screenshot `screenshots/round3-invalid-config.png`; it showed the configuration error and dictionary-unavailable state.

The current release directory was copied to `C:\Temp\lingxi-nsh-settings-parity-20261114\round3-postfix-long-package\lingxi-installed-resources-with-a-deliberately-long-path-for-settings-parity-20261114`. Before launch, its executable and official dictionaries were hashed; the copied executable SHA-256 is `9cbf4fa3d2341a54b9dd904256fa93e961c37b7e2c06a276780ed8ce5bb1efa1`. At both sizes its dictionary page displayed the wrapped `\\?...base.lx` path and 600,000 entries / 434,942 keys. Replacing its `config.json` with a directory and applying a threshold displayed the real warning `已生效但未保存：configuration I/O failed: 拒绝访问。 (os error 5)`. Evidence is `task4-round3-native-long-corrected.json` and `screenshots/round3-longpath-{1000,640}-{dictionary,real-error}.png`; valid configuration was restored in `finally`.

The new package's native paging probe entered `ni` with page size 5. Page 1 exposed `1 你`, `2 尼`, `3 妮`, `4 拟`, `5 泥`; `下一页` exposed `1 妳`, `2 倪`, `3 逆`, `4 暱`, `5 腻`. UI Automation `InvokePattern` on visible page-2 button `1 妳` committed exactly `妳`, cleared the encoding and left `已提交：妳`; the activation method and owned-window screenshots are recorded in `task4-native-fix-round1.json` and `fix-round1-page{1,2}*.png`.

The new package's keyboard probe entered full-pinyin `nihao`, then used physical Down, Tab and Right before Space. Down changed the visible page and selection to `你要`; Tab kept the visible selection at `你要`; Right changed it to `你还`; Space committed exactly `你还` and cleared the encoding. This is successful pre-Space navigation and commit evidence, recorded in `task4-native-composition-navigation.json` and its five owned-window screenshots. A separate Xiaohe `nihc` probe showed decoded composition `nihao` while the raw commit record preserved raw-input semantics (`已提交：nihaonihc` in that isolated sequence); it does not claim that decoded text was committed. Numeric selection, orientation and pause/resume were also exercised.

The remaining mandatory native gate is Preferences keyboard category traversal and activation. On the rebuilt package, an owned-window physical click established General `HasKeyboardFocus=true`; twelve physical TAB events all left the focus on General, and TAB+Space and TAB+Enter left General active. A targeted second probe used UIA `SetFocus()` on Candidate: `IsKeyboardFocusable=true` and `HasKeyboardFocus=true` were observed, but physical Space and Enter left the focus on Candidate and left the General page's 23 UIA names unchanged. Evidence is in `task4-postfix-preferences-focus.json` and `task4-postfix-preferences-candidate-focus.json`. This is a concrete Windows runtime/framework limitation, not a headless assertion: the declared `ViewRef.focus()` and `focusable` documentation scopes Tab traversal to platforms that implement it (explicitly macOS/web), and `KeyBindingOptions.passThrough` only affects keys consumed by app bindings. `Workbench.tsx` removes its bindings while Preferences is open; the installed runtime exposes only `nsh-windows-app.exe` and `nsh-windows-host.exe`, with no supported public Windows focus traversal API or readable implementation. Building an app-specific focus router would risk divergent Tab and accessibility semantics, so no unsupported product edit was made.

The historical real-pixel presentation results remain `63.6063 / 33.0539 / 32.2648 ms` P95 with `external_boundary_confirmed`; the ≤20 ms P95 target remains unmet. The detailed command records, screenshots, JSON probes and report are in the verification evidence root and the [verification record](../../docs/superpowers/verification/2026-11-14-nsh-macos-settings-parity.md). Installer/signing, separate-user installation, second-display, macOS, Linux and Android acceptance remain outside this Windows package task.

### Performance (2026-11-13)

The foundation measurements below precede the final latency-plan validation recorded later in this section. Hardware reported by Windows: 13th Gen Intel Core i9-13900H, 20 GiB RAM, Windows 11 build 28000. Both foundation runs used the release build and 201 measured samples after 20 warmups.

| Measurement | P50 | P95 | P99 | Max |
| --- | ---: | ---: | ---: | ---: |
| Direct `WindowsHost::process_key` + owned snapshot | 1.4189 ms | 1.9224 ms | 2.1843 ms | 2.2880 ms |
| SendWait `n` → first candidate highlight changes a real screen pixel | 31.5297 ms | 33.9529 ms | 62.6547 ms | 63.2300 ms |

The native probe excludes NSH rendering; reproduce it with `cargo run --release --manifest-path platform-only/windows/Cargo.toml --example l1_perf`. The pixel probe uses 1×1 GDI polling, with UI Automation only outside the timed region, and includes OS key injection. Its stopwatch starts immediately before the synchronous `SendWait('n')` call, so the reported interval includes key injection through the first candidate pixel change. Run the packaged Workbench, then `powershell -NoProfile -ExecutionPolicy Bypass -File platform-only/windows/scripts/measure-ui-latency.ps1 -Samples 201`. Its P95 exceeds the 20 ms target, so first-visible performance **does not currently meet the target**. No average-only substitution or UIA-only proxy is used for this conclusion.

The latency investigation did not find an application-side computation bottleneck. During diagnosis, temporary opt-in app instrumentation (removed before delivery) recorded the key handler at 71–114 µs, the following small commits at 15–29 µs, candidate measurement/layout below 0.8 ms and the host/controller path below 3 ms. The same host boundary can be inspected with `nsh run --release --trace --target windows --verbose`; its trace reports key events and commit timings, but does not timestamp the final physical pixel. For this tested path, the real-pixel measurements fall into display-phase bands near 31–33 ms and 62–65 ms, consistent with a compositor/presentation boundary. The inspected repository exposes no frame scheduler, swap-chain, vsync, present, refresh-rate or compositor control for changing that boundary; the evidence does not prove a single framework or driver cause.

The probe is an indirect display observation: it samples one fixed 1×1 pixel inside the first candidate button and treats an RGB-distance change above 60 as the visibility event. It does not cover other keys, refresh rates, window positions, candidate layouts or rendering paths. The strongest application-level experiment—requesting one `requestAnimationFrame` after each key—made the result worse (P50 31.4792 ms, P95 62.2745 ms, P99 62.6965 ms, max 65.5953 ms), so it was removed. A minimal app change did not reach the 20 ms P95 target; meeting it would require changing or validating the NSH Windows present/frame-latency policy, outside this first-version shell scope.

Three additional 201-sample real-pixel rounds after reverting the experiment recorded:

| Round | P50 | P95 | P99 | Max |
| --- | ---: | ---: | ---: | ---: |
| 1 | 31.2743 ms | 32.9789 ms | 33.4815 ms | 62.6758 ms |
| 2 | 62.6383 ms | 63.8397 ms | 64.4964 ms | 64.9310 ms |
| 3 | 62.5670 ms | 63.9205 ms | 64.5311 ms | 67.7557 ms |

The two stable bands show that the result is sensitive to the starting display phase; the end-to-end target remains unmet in every round. These measurements preserve the required 201 samples and real 1×1 GDI pixel definition.

#### Final latency-plan validation (2026-11-13)

Task 2 measured the direct release host path at P50 **1.3645 ms**, P95 **1.6172 ms**, P99 **1.8975 ms**, max **2.1076 ms**. Its timer includes key cloning and `WindowsHost::process_key` through the owned snapshot return; it excludes OS injection, NSH rendering and screen presentation. Its real-screen P95 values were **32.6871 / 64.0412 / 63.9454 ms**, consistent with Task 1's **32.9620 / 63.6233 / 63.3944 ms**. Together with the temporary instrumentation ranges above, this leaves repository-owned work far below the observed display gap. Task 3 was skipped: no optimization or timing change was justified.

The final code state is unchanged from `514f7cc85dd13c141838f66e42c58e55300b3d2a`. Three new, sequential release measurements used the same Task 1 packaged Workbench and verified dictionary identities, the unchanged script, 20 warmups per invocation, 201 samples per run, and the same fixed 1×1 GDI pixel at `(452,729)`. The stopwatch remained immediately before synchronous `SendWait('n')`, including OS injection:

| Final run | P50 | P95 | P99 | Max |
| --- | ---: | ---: | ---: | ---: |
| 1 | 31.7492 ms | 62.5448 ms | 63.3902 ms | 63.9386 ms |
| 2 | 31.3095 ms | 32.9194 ms | 33.8282 ms | 63.4746 ms |
| 3 | 32.5040 ms | 63.5118 ms | 64.1316 ms | 64.9841 ms |

The **≤20 ms P95 gate remains unmet in all three final runs**. The outcome is an isolated compositor/presentation boundary for this measured path, with no repository frame/present control available. Changing that boundary requires independently measured runtime evidence or a supported control surface; these results do not establish broader Windows performance support. Machine-readable runs and package/resource identity checks are retained outside Git at `C:/Temp/lingxi-nsh-latency-20261113-task4/`; the [validation report](../../docs/superpowers/verification/2026-11-13-nsh-cross-platform-ui.md#final-first-candidate-latency-plan-validation) records the identities and exact package-check commands. Final checks passed: `cargo test --all-targets` (32 tests plus the example target), `nsh check`, and `nsh test` (52/52). No source optimization was retained.

### Presentation-boundary investigation (2026-11-13, `nsh-presentation`)

This follow-up records the accepted Tasks 1–3 of the [presentation-boundary plan](../../docs/superpowers/plans/2026-11-13-nsh-windows-presentation-boundary.md). The earlier foundation and latency-plan sections remain historical evidence with their own package identities and timing rows. This investigation built its release package from `ce31d124f30f35bd722316a4c02c5fb8d0944f96`; the executable at `nsh/desktop/.nsh/out/lingxi-desktop/lingxi-desktop.exe` is 66,030,592 bytes, SHA-256 `5640a93f7c04dc611d37a924600539c0cb3dc10c77f547fbe34a3b1d3eb46b23`. Packaged `base.lx` is 53,270,120 bytes, SHA-256 `3173ba4357952efecde6449453df1988cf63fef472779905c821f1c8f5ed4eef`; packaged `domain.lx` is 38,329,568 bytes, SHA-256 `f691f2eb7910d5e04130bca72ff517a1264a5eff40a06e2230067b330f3066c0`.

The measured environment was Windows 11 Professional `10.0.28000`, build 28000, QEMU Standard PC (Q35 + ICH9, 2009), 21,452,304,384 bytes RAM. The active Microsoft Remote Display Adapter used driver `10.0.28000.3365`, resolution 3024×1898, 32 Hz and 200% scaling / 192 DPI in session `RDP-Tcp#0`, client `MacBook-Pro-M3`. Intel Iris Xe was present without a current resolution or refresh rate; a second display environment was `comparison_unavailable`. The [scoped verification section](../../docs/superpowers/verification/2026-11-13-nsh-cross-platform-ui.md#presentation-boundary-investigation-2026-11-13-nsh-presentation) records the complete toolchain and display matrix.

All three sequential valid runs used the unchanged release-package probe, 20 warmups, 201 samples, and the same 1×1 GDI pixel `(158,435)`. The stopwatch started immediately before synchronous `SendWait('n')`, including OS injection through the first RGB-distance change above 60; UI Automation located the candidate outside the timed region. No row was excluded or app restart required.

| Investigation run | P50 | P95 | P99 | Max |
| --- | ---: | ---: | ---: | ---: |
| 1 | 61.8171 ms | 63.6063 ms | 64.3555 ms | 68.8274 ms |
| 2 | 31.3750 ms | 33.0539 ms | 33.4259 ms | 64.8238 ms |
| 3 | 31.2967 ms | 32.2648 ms | 33.0015 ms | 62.6000 ms |

The prior direct-host baseline was P50 1.3645 ms, P95 1.6172 ms, P99 1.8975 ms, max 2.1076 ms. It measures cloned input through `WindowsHost::process_key` and owned snapshot return, excluding OS injection, NSH rendering and screen presentation. It is historical and cross-package relative to this investigation's frozen executable. The earlier host/controller <3 ms and candidate measurement/layout <0.8 ms observations share that caveat; they do not provide a same-package end-to-end decomposition or first-pixel timing.

Task 2 concluded `external_boundary_confirmed`: the resolved `nsh-core` `Core::commit()` returns a platform-facing `MountBatch`. No application-accessible supported frame scheduler, invalidation/refresh, swap-chain, vsync, present, refresh-rate or compositor control was identified in the inspected application/host boundary. This does not establish absence of internal runtime/platform mechanisms. The remaining gap is beyond the measured app/host stages for the tested package, input and display; the evidence does not identify a particular runtime, driver, OS or compositor cause. Task 3 explicitly stopped without a source experiment, rebuild or new timing rounds.

**The ≤20 ms P95 gate remains unmet in all three investigation runs.** The investigation closes as boundary characterized, with a second display comparison unavailable and no supported application control to exercise. Evidence remains outside Git at `C:/Temp/lingxi-nsh-presentation-boundary-20261113/`. Task 4 checks passed with exit 0: package-directory `cargo test --all-targets` (32 tests plus the zero-test example target), and the mandated absolute NSH `check` and `test` commands targeting `D:/Workspace/Lingxi/nsh/desktop` (52/52 tests). The verification section records those exact commands and their checkout scope. This follow-up changes documentation only.

### Native visual QA (2026-11-13)

The packaged release executable was exercised in a real Windows window with UI Automation used to focus the input control and real screen captures taken from the desktop. The isolated test states all rendered successfully:

| State | Result |
| --- | --- |
| Light theme, horizontal candidates, width 280 | Pass; candidates remained on one row |
| Light theme, vertical candidates, width 800 | Pass; candidates rendered as a vertical list |
| Light theme, vertical width 800 after resize to 700×500 | Pass; window resized and content remained visible |
| Dark theme, vertical width 800 | Pass; dark background and semantic text/selection colors rendered |
| Restart with vertical width 800 persisted in isolated `APPDATA` | Pass; the packaged app loaded the saved state and rendered it |

Screenshots and the machine-readable result are retained outside the repository at `C:\Temp\lingxi-native-qa-20261113\`: `light-horizontal-280.png`, `light-vertical-800.png`, `light-vertical-800-resize-700x500.png`, `dark-vertical-800.png`, `light-vertical-800-after-restart.png`, and `direct-render-report.json`. The earlier native UI Automation run also invoked the Preferences controls and read saved settings back after restart, as recorded in the foundation evidence above. In the current run, the NSH settings scroll surface did not expose `ScrollPattern`, so the current screenshots use isolated config states; this run does not claim a new direct Preferences slider/orientation click-path result.

### Acceptance still to perform

- [x] Narrow/wide candidate widths, light/dark switching and resize in the real native visual runtime; screenshots and report retained outside the repository.
- [ ] Installer creation/signing and installation under a separate Windows user account. Inno Setup is not installed; NSH emitted an `.iss` file but no installer.

### Modes and platform-key verification (2026-11-15, fix round 1)

The current packaged Windows release was built from source `b144a0227c3f5120a2e59a05ecabe3911bc72d04` and verified against EXE SHA-256 `969f94c5f1968c53e8688baf5a50e7614402aeb74609dc97155364c256074bbe`, UI bundle `nsh/bundle.nshc` SHA-256 `26b0d42f3bc1b94e240df4d8b9e1d6f83185d7209b5de76a69f007f38a4602bb`, and package ZIP SHA-256 `0e0a85034192cb84413b2c17eb0b660160757db86d9ff299dd1a97f87d65a0ff`. Full package identity and payload hashes are recorded outside Git at `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-package-identity.json`.

Fix-round settings evidence used BOM-free config writes, actual UI clickable points, isolated child `APPDATA`, and owned HWND checks. It asserted UI and disk values for Shift/Control/Caps Lock/disabled, Chinese and English punctuation widths, and smart punctuation; restart/reload, wrong-type JSON, and applied-unsaved save-error behavior all passed. The machine record is `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix1-settings-pass3/settings.json`.

Release semantic evidence passed six bounded synthetic-input cases, and the existing native-controls record passed six L1 navigation/raw-commit cases. Width evidence captured actual PNGs at 2000×1600 and 1280×1600 physical client sizes at 192 DPI, including long-path dictionary content and a real save-error surface. Records and screenshots are indexed by the [modes and platform keys verification](../../docs/superpowers/verification/2026-11-14-nsh-modes-keys.md) and detailed Task 4 report (local archive `.superpowers/sdd/2026-11-14-nsh-modes-keys/task-4-report.md`).


### Modes and platform-key verification (2026-11-15, fix round 2)

Round 2 reused the same package and canonical Windows evidence; no product source changed. The controls/width helper passed with six current-release PNGs at logical 1000 and 640 widths, top/lower Preferences captures, UIA bounds/scroll records, and a multiline production configuration error from a valid BOM-free file with an invalid `selection_threshold` string. Evidence: `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix2-controls-width/controls-width.json`.

The platform-key helper retained exact synthetic raw-key assertions and exited 2. Shift symbol/repeat behavior, disabled switching, Xiaohe raw `nihc` exact-once, two Preferences cycles, and orderly close passed. Configured Control-alone and CapsLock did not flip the current release mode despite disk values `control` and `capsLock`; the pure host CapsLock regression passed 1/1. This remains an unresolved native/bridge/runtime discrepancy pending event-chain tracing. Evidence and source-boundary notes: `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix2-platform-keys/platform-keys-investigation.json`.

The punctuation matrix executed 9 data-driven cases over Chinese/English width settings and smart punctuation, including comma/period/question/exclamation, decimal, URL/email/date/path, and quotes. It exited 2: the current harness did not observe the expected Chinese composition after `nihao`, so Chinese cases remain FAIL/incomplete; two direct English cases passed. Evidence: `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix2-punctuation-matrix/punctuation-matrix.json`. No physical keyboard or alternate layout claim is made.

Physical keyboard F, alternate layout, full accessibility navigation, historical pixel P95, startup I/O, unresolved modifier transport, and complete punctuation semantics remain open.


The final real-screen first-candidate P95 values remain above the 20 ms target: **62.5448 / 32.9194 / 63.5118 ms**. The direct host path is within its separate local budget, but it does not replace the real-screen measurement. Installer creation, installation under a separate Windows user, and code signing remain unverified; NSH produced an `.iss` description, not a signed installer. An independent gstack/design-builder review is also unverified, so this evidence does not claim that review.

Linux native implementation and display/input acceptance are blocked by the lack of a runnable Linux environment and display backend. Android IME implementation and acceptance are blocked by the lack of Android SDK/NDK/JDK/Gradle and emulator/device access. These gates must be satisfied before either target is described as implemented or supported.


No TSF or other system-wide IME integration, AI features, Linux fcitx5, Android, installer signing, or independent design-builder review is included in this foundation.

### Current Task 4 final fix wave (2026-11-15, source 68d286768e217b31b21e343224fff60670170c24)

The actual native repeat stream is now covered at the host boundary. The RED test interleaved `KeyDown(Unidentified, repeat=false)`, `Text("1", repeat=false)`, `KeyDown(Unidentified, repeat=true)`, and `Text("1", repeat=true)`; before the correction, the repeated keydown cleared the candidate marker and the repeated text committed an idle digit. The same stream was exercised for Space. `WindowsHost` now preserves the marker only across repeated `Unidentified` keydown events and continues clearing it at fresh keydown, keyup, focus-loss, selection and paging boundaries. Idle digit and English repeated text remain direct commits. The corrected host test passed 1/1, and the idle/English preservation test passed 1/1. RED/GREEN output is retained at `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/final-fix-host-repeat-red.log` and `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/final-fix-host-repeat-green.log`.

The source correction commit preceded the release build. The canonical build command was run from the worktree root with `nsh/desktop/scripts/build-windows.ps1`; its literal Rust sections were 3 + 15 + 25 + 21 + 20 + 17 = **101 passed**, NSH check passed, and NSH test reported **89 passed, 0 failed**. The NSH result reconciles as `src\lib.rs` native window-input **13**, plus JavaScript **76**: Preferences 20, Workbench 14, candidate layout 8, native 12, theme 4 and workbench controller 18. The former 88 total was 13 native plus 75 JavaScript before the final Workbench session assertion. Build stdout is `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/final-fix-canonical-build-68d28676.log`; explicit `cd platform-only/windows && cargo test --all-targets` stdout is `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/final-fix-all-targets-68d28676.log` and passed 101 tests plus a zero-test example target.

The release package was built from source `68d286768e217b31b21e343224fff60670170c24`. EXE: **66,256,896 bytes**, SHA-256 `694b0907a4140f03adf76af85622f55b729e60f8e47241dbe42b464cc4d163dc`; UI bundle: **35,286 bytes**, SHA-256 `629aaa7c16230ed34e236f44375fef69e3caf209a7110fe2549a63bb5e9be36f`; ZIP: **76,492,316 bytes**, SHA-256 `fbbfb00d51878e47af4b53e95978c61ff417f0b046d45f32105bda8f2362b334`. The complete 11-payload identity record is `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/final-fix-package-identity-68d28676.json`.

Fresh release proof used owned foreground HWND/UIA, child-only APPDATA and bounded Win32 key input. The affected repeat package record `C:/Temp/lingxi-nsh-english-emoji-20261114/final-fix-native-affected-repeat-3.json` passed 7 bounded cases, including real held digit and Space key paths with one submitted target and no extra encoding, active composition preservation while Shift was held through Preferences release, English/Emoji selection and independent source disable. The current punctuation matrix against this package passed 12/12 at `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/final-fix-current-punctuation-proof-68d28676-rerun/punctuation-matrix.json`. Current host performance is recorded at `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/final-fix-current-host-perf-68d28676.log`: 201 samples, P50/P95/P99/max **1.2701 / 1.3996 / 2.2175 / 2.7389 ms**, excluding NSH rendering.

The component fixture now reports the live capture session and active prop. The production lifecycle test observed the initial session and a later replacement session with `active: true`; it also rejected stale input/status callbacks and accepted no stale commit. The Workbench test command passed **14/14**, with its complete log at `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/final-fix-workbench-session.log`.

The earlier broad native failure is diagnosed rather than relabeled: its preserved APPDATA config ended with `english_candidates_enabled: true` and `emoji_candidates_enabled: false` after the preceding intentional independent-disable/pending-pair sequence, while the harness expected both sources to be enabled immediately after reload. A corrected copy changed only that expected Emoji state to disabled and ran in fresh isolated APPDATA; it passed 38 records. The original failure remains at `C:/Temp/lingxi-nsh-english-emoji-20261114/final-fix-native-current.json`, and corrected evidence is `C:/Temp/lingxi-nsh-english-emoji-20261114/final-fix-native-current-corrected-2.json`.

Physical Preferences keyboard F, alternate layout, accessibility traversal, historical real-screen P95 above 20 ms, startup I/O, installer/signing and non-Windows gates remain open. Parent review is required before this wave is accepted.

### Current Task 4 recovery note (2026-11-15, source f9c3a874)

The current Windows package remains in progress. Package identity is recorded at `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix4-final-release/package-identity.json`: EXE SHA-256 `068265bd9e647864b876da75e01d2410f5eff02587b6f4d24cb0b006cbd44f33` (66,255,872 bytes), UI bundle SHA-256 `26b0d42f3bc1b94e240df4d8b9e1d6f83185d7209b5de76a69f007f38a4602bb` (35,073 bytes), and ZIP SHA-256 `d8ad78ab40f09fb1dd07b4bc9bcd260d47ef92a3a283596af887abb50ab11bc8` (76,491,659 bytes). The manifest/resource hashes match.

The current package punctuation matrix remains 10/12 PASS: `cn-url` and `cn-email` are still FAIL. A fresh source-only actual-host fixture at `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix4-production-host-trace-round4-url-email/trace.jsonl` drove both cases with Chinese mode, halfwidth punctuation, smart punctuation enabled, and CapsLock false. The 216-line/49,540-byte trace records the actual `NshWindow`, production component availability, shared conversion, and DesktopHost. It reaches the URL/email prefixes, then shows the first `a`/`x` continuation arriving unchanged through component/shared conversion while DesktopHost has empty structured context and creates Chinese candidates; subsequent periods commit `啊.`/`月.`. This is a concrete runtime RED, not an exact package PASS. The earlier 7,483-byte CapsLock-stalled trace remains preserved separately and is not counted as URL/email evidence.

The package build/test evidence is reused from the unchanged current package: Windows groups 3 + 15 + 22 + 21 + 20 + 17 passed, NSH 88/88 passed, and the release host timing record has 201 samples with P50/P95/P99/max `1.207300/1.358200/1.808400/1.882100 ms`, excluding NSH rendering. Physical keyboard F, alternate layout, real-screen ≤20 ms P95, startup I/O, Preferences keyboard accessibility, unknown/dead/IME, full punctuation semantics, and installer/signing gates remain open. See the [current modes and platform keys verification](../../docs/superpowers/verification/2026-11-14-nsh-modes-keys.md) and Task 4 recovery report (local archive `.superpowers/sdd/2026-11-14-nsh-modes-keys/task-4-fix4-report.md`) for evidence paths and limits.

### Current Task 4 source correction (2026-11-15, Shift-prefix fix)

The f9 package failures and the pre-fix component/shared/DesktopHost RED remain preserved in the verification record. The parent-approved trace localized the first drop to the temporary Shift raw-commit path in `platform-only/windows/src/host.rs:325-342`, which omitted `PunctuationState::did_commit` after a successful temporary `Enter` commit. Commit `5f1073147357de6a9d429fce88f9cda889324e8e` adds that one call and a focused host regression at `platform-only/windows/tests/host_input.rs:526`; the regression passes URL/email in both Chinese punctuation widths with per-message snapshot/consume-once checks.

The corrected canonical build used process-local `CARGO_TARGET_DIR=C:\Temp\lingxi-nsh-english-emoji-20261114\proof\target` and exited 0. Windows groups passed **3 + 15 + 23 + 21 + 20 + 17 = 99**, NSH passed **88/88**, and package/resource validation completed. Current identity is recorded at `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix4-current-package-identity-5f107314.json`: EXE **66,255,872 bytes**, SHA-256 `bf9007d006ea376b827cc79f1a0830ad73ac4feccb327c554a459029e13b2271`; UI bundle **35,073 bytes**, SHA-256 `26b0d42f3bc1b94e240df4d8b9e1d6f83185d7209b5de76a69f007f38a4602bb`; ZIP **76,491,642 bytes**, SHA-256 `6d089a7661546e0ea52688383f1404a6ad1573bb5154a990ef755f910ad5466f`. All 11 ZIP payloads and four manifest resources match.

The current owned-window/UIA punctuation matrix at `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix4-current-release-punctuation-o/punctuation-matrix.json` passes **12/12** with child-only APPDATA and synthetic SendKeys/keybd_event input. It records `capsInitial=false` and `capsRestored=true`; `cn-url` commits `https://a.com` and `cn-email` commits `x@y.com`. Current-source release host timing at `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix4-current-host-perf-5f107314.log` is 201 samples, P50/P95/P99/max **1.206500/1.319600/1.883300/2.030600 ms**, excluding NSH rendering.

This scoped fix does not close physical keyboard F, alternate layout, full Preferences keyboard accessibility, startup I/O, historical real-screen ≤20 ms P95, unknown/dead/IME, broader modifier/punctuation, installer/signing, or non-Windows gates. Milestone B remains incomplete. The full evidence is in the [updated verification record](../../docs/superpowers/verification/2026-11-14-nsh-modes-keys.md) and updated Task 4 fix4 report (local archive `.superpowers/sdd/2026-11-14-nsh-modes-keys/task-4-fix4-report.md`).

## Dictionary and learning verification (2026-11-15)

Task 5 source commit `6f9a2e79e8677849bf42e1ba4b20b239eb276b35` adds trusted producer normalization for development dictionary paths and invalidates stale native picker results when the dictionary context changes. The existing import-side `ParentDir` rejection remains unchanged. Source tests, `nsh check`, the Workbench suite (16/16), Windows Cargo all-targets, and the official `build-windows.ps1` command completed without a reported test failure.

The historical package identity and native records are retained at `C:/Temp/lingxi-nsh-dictionary-learning-20261115/`: `task5-package-inventory.json`, `native-launch-smoke.json`, and `native-ui-library.json`. That executable is 66,591,744 bytes with SHA-256 `f4d78accc29f4528288b47ec6a89770791623cc75734f62b26a7c00fb35d9385`; that ZIP is 76,617,025 bytes with SHA-256 `ef6839f428bce66f0d1d734d16dbfd3635c0803502cdf1faaa6a8fb6d95c0d34`. The package launched in an isolated child-only `%APPDATA%` and UI Automation read the bundled base (600,000 entries) and domain (862,255 entries) metadata. Preferences, dictionary navigation, base selection and extension toggling passed. Import and export native dialog discovery remained incomplete in that historical attempt; the separate continuation below records subsequent evidence.

The required `cargo run --manifest-path platform-only/windows/Cargo.toml --release --example l1_perf` command, plus a larger-stack release rerun and a debug rerun, ended with Windows `STATUS_STACK_OVERFLOW` before samples. No P50/P95/P99/max metric is claimed. The detailed historical gate matrix and exact command outcomes are in [the Task 5 verification record](../../docs/superpowers/verification/2026-11-15-nsh-dictionary-learning.md).

The follow-up Task 5 continuation exercises these native dialogs and records both the original source package and an explicitly authorized, narrowly scoped correction with separate evidence. Its test evidence reproduces and fixes stale maintenance views after idle adoption. See the continuation execution report (local archive `.superpowers/sdd/2026-11-15-nsh-dictionary-learning/task-5-continuation-report.md`); this pointer does not supersede any unresolved acceptance gate above.

### Current package reconciliation (2026-11-19)

Current product source `a14c36600f322da0188b7967979c25a432b25525` contains a one-line heap allocation for the 1 MiB `copy_bounded` buffer. The exact source passed Release all-targets **261/0/1**, explicit NSH **124/124**, and host-only Release `l1_perf` P50/P95/P99/max **1.301500 / 1.472600 / 1.836300 / 2.176800 ms** (20 warmups/201 samples, no NSH rendering). The unchanged official build script produced a package after a retained OpenSSL child-PATH fixture correction; all 11 payloads match their ZIP entries. ZIP SHA-256 is `9547ca7b0fdc22076d7e07cc030e59a5b3e6f89bdb8d39855a8bfe835337147c`.

The fixed package passed a bounded real native-dialog import smoke (5/5), retained inactive-import semantics and a byte-identical private dictionary, and recorded owned 192-DPI wide/narrow captures. Complete parent-pinned native behavior, the exact delta and current package are mapped separately in [the verification record](../../docs/superpowers/verification/2026-11-15-nsh-dictionary-learning.md) and Task 5 report (local archive `.superpowers/sdd/2026-11-15-nsh-dictionary-learning/task-5-report.md`). Native capture/#19, physical keyboard F, installer/signing, startup/import I/O and NSH rendering latency remain open; no PMv2 claim is made for the capture runner.

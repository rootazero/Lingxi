# Runs the product SAPI dictation path (zh-CN, in-process) over a 22050 Hz list on Windows.
#
#   # on the Mac: python3 -m voice_eval.manifest derive --rate 22050
#   #             python3 -m voice_eval.manifest list --rate 22050 --root 'C:\...\data' > win.tsv
#   pwsh -NoProfile -File run-windows.ps1 -Source C:\...\src -List C:\...\win.tsv -Out C:\...\results
#
# Writes <Out>\windows-sapi-fast.jsonl. Results stay outside the repo and are never committed.
# Known limit: the synthetic input is one in-memory stream, so there is no realtime pass.
param(
    [Parameter(Mandatory)] [string] $Source,
    [Parameter(Mandatory)] [string] $List,
    [Parameter(Mandatory)] [string] $Out,
    [string] $TargetDir = (Join-Path (Split-Path $Source) 'target')
)
$ErrorActionPreference = 'Stop'
if (-not (Get-Command cargo -ErrorAction SilentlyContinue) -and $env:CARGO_HOME) {
    $env:Path = "$env:CARGO_HOME\bin;$env:Path"
}
$env:CARGO_TARGET_DIR = $TargetDir
Push-Location (Join-Path $Source 'platform-only\windows')
try {
    cmd /c "cargo build --release --example voice_eval 1>&2"
    if ($LASTEXITCODE -ne 0) { throw "build failed ($LASTEXITCODE)" }
} finally { Pop-Location }
New-Item -ItemType Directory -Force $Out | Out-Null
$result = Join-Path $Out 'windows-sapi-fast.jsonl'
cmd /c "`"$TargetDir\release\examples\voice_eval.exe`" --list `"$List`" > `"$result`""
if ($LASTEXITCODE -ne 0) { throw "voice_eval failed ($LASTEXITCODE)" }
Write-Output $result

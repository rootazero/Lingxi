# Uses an installed Lingxi as its user does: its window shows, Setup can replace it while it runs, and closing the
# window ends it. It needs a desktop session, and it installs the given Setup.
param(
    [Parameter(Mandatory)][string]$App,
    [Parameter(Mandatory)][string]$Setup,
    [Parameter(Mandatory)][ValidateSet('ALLUSERS', 'CURRENTUSER')][string]$Scope,
    [Parameter(Mandatory)][string]$Log
)
$ErrorActionPreference = 'Stop'

function Start-App {
    $process = Start-Process $App -PassThru
    $null = $process.Handle  # Keeps the exit state readable.
    $deadline = (Get-Date).AddSeconds(60)
    # A visible error dialog also has a MainWindowHandle. Wait for the settings window itself.
    while (-not $process.HasExited -and $process.MainWindowTitle -ne '灵犀偏好设置' -and (Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 250
        $process.Refresh()
    }
    if ($process.HasExited) { throw "Lingxi ended by itself with exit code $($process.ExitCode)." }
    if ($process.MainWindowTitle -ne '灵犀偏好设置') { $process.Kill(); throw 'Lingxi did not show its settings window.' }
    $process
}

$running = Start-App
"Window shown: $($running.MainWindowTitle)"
$install = Start-Process $Setup -PassThru `
    -ArgumentList "/$Scope", '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', "/LOG=`"$Log`""
$null = $install.Handle
if (-not $install.WaitForExit(600000)) { throw 'Setup did not finish in 10 minutes.' }
if ($install.ExitCode -ne 0) { Get-Content $Log -Tail 60; throw "Setup failed while Lingxi was running: $($install.ExitCode)" }
if (-not $running.HasExited) { throw 'Setup replaced the files of a Lingxi that is still running.' }
'Setup closed the running Lingxi and replaced it.'

$running = Start-App
$null = $running.CloseMainWindow()
if (-not $running.WaitForExit(30000)) { $running.Kill(); throw 'Lingxi still runs after its window was closed.' }
'Closing the window ended Lingxi.'

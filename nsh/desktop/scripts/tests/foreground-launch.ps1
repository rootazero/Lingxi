#Requires -Version 7
# Use from a normal, visible, non-elevated process on the exclusive Windows-test desktop.
param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$RunId,
    [Parameter(Mandatory)][ValidateSet('Foreground','Simulator','Verified','Independent')][string]$Mode)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/foreground.ps1" -Root $Root -RunId $RunId
Initialize-TestCopy $Root $RunId
. "$PSScriptRoot/foreground-input.ps1" -Root $Root -RunId $RunId
Assert-InteractiveDesktop

# A hidden scheduler process may display windows that never receive foreground
# activation. Show a test-owned starter normally. Never force activation.
Add-Type -AssemblyName System.Windows.Forms
$form = [System.Windows.Forms.Form]::new()
$form.Text = "Lingxi Windows-test / $RunId / $Mode"
$form.Width = 480
$form.Height = 175
$label = [System.Windows.Forms.Label]::new()
$label.Dock = 'Fill'
$label.TextAlign = 'MiddleCenter'
$label.Text = 'Lingxi preview tests running. Leave the keyboard and mouse idle.'
$form.Controls.Add($label)
try {
    $form.Show()
    [System.Windows.Forms.Application]::DoEvents()
    if ([PreviewInput]::GetForegroundWindow() -ne $form.Handle) { throw 'launcher did not activate' }
    $options = if ($Mode -eq 'Foreground') {
        "$PSScriptRoot\foreground.ps1",'-Phase',$Mode
    } else {
        "$PSScriptRoot\foreground-observe.ps1",'-Mode',$Mode
    }
    $start = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
    $start.UseShellExecute = $false
    foreach ($arg in @('-NoLogo','-NoProfile','-NonInteractive','-File') + $options + @('-Root',$Root,'-RunId',$RunId)) {
        $start.ArgumentList.Add($arg)
    }
    $child = [Diagnostics.Process]::Start($start)
    while (!$child.WaitForExit(100)) { [System.Windows.Forms.Application]::DoEvents() }
    if ($child.ExitCode -ne 0) { throw "$Mode failed, inspect the phase log" }
} finally {
    $form.Close()
    $form.Dispose()
}

param([int]$Samples=201,[string]$Output="$env:TEMP/lingxi-pixel-perf.json")
# Run the release packaged Workbench first. The probe resets with Escape before each sample.
# It detects the first candidate by its UIA name (`1 ...`), independent of other visible buttons.
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
$w=[System.Windows.Automation.AutomationElement]::RootElement.FindFirst([System.Windows.Automation.TreeScope]::Children,(New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty,'lingxi-desktop')))
if ($null -eq $w) { throw 'lingxi-desktop window not found' }
$p=Get-Process | Where-Object {$_.MainWindowTitle -eq 'lingxi-desktop'} | Select-Object -First 1
$shell=New-Object -ComObject WScript.Shell
$null=$shell.AppActivate($p.Id)
Start-Sleep -Milliseconds 500
$buttonCondition=New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty,[System.Windows.Automation.ControlType]::Button)
function Buttons { return $w.FindAll([System.Windows.Automation.TreeScope]::Descendants,$buttonCondition) }
function CandidateButton {
  $buttons=Buttons
  for($i=0;$i -lt $buttons.Count;$i++) {
    if ($buttons.Item($i).Current.Name -match '^1 ') { return $buttons.Item($i) }
  }
  return $null
}
function WaitGone {
  $watch=[System.Diagnostics.Stopwatch]::StartNew()
  while ($null -ne (CandidateButton)) {
    if ($watch.ElapsedMilliseconds -gt 3000) { throw 'candidate clear timeout' }
    Start-Sleep -Milliseconds 1
  }
}
for($i=0;$i -lt 20;$i++) {
  [System.Windows.Forms.SendKeys]::SendWait('{ESC}')
  WaitGone
  [System.Windows.Forms.SendKeys]::SendWait('n')
  $watch=[System.Diagnostics.Stopwatch]::StartNew()
  while ($null -eq (CandidateButton)) { if ($watch.ElapsedMilliseconds -gt 3000) { throw 'candidate warmup timeout' }; Start-Sleep -Milliseconds 1 }
}
$first=CandidateButton
$rect=$first.Current.BoundingRectangle
$x=[int]$rect.X+10
$y=[int]$rect.Y+10
$bitmap=New-Object System.Drawing.Bitmap 1,1
$graphics=[System.Drawing.Graphics]::FromImage($bitmap)
function Pixel {
  $graphics.CopyFromScreen($x,$y,0,0,(New-Object System.Drawing.Size 1,1))
  return $bitmap.GetPixel(0,0)
}
function Changed($before) {
  $after=Pixel
  return ([Math]::Abs($after.R-$before.R)+[Math]::Abs($after.G-$before.G)+[Math]::Abs($after.B-$before.B)) -gt 60
}
$values=@()
for($i=0;$i -lt $Samples;$i++) {
  [System.Windows.Forms.SendKeys]::SendWait('{ESC}')
  WaitGone
  Start-Sleep -Milliseconds 5
  $before=Pixel
  $watch=[System.Diagnostics.Stopwatch]::StartNew()
  [System.Windows.Forms.SendKeys]::SendWait('n')
  while (-not (Changed $before)) {
    if ($watch.ElapsedMilliseconds -gt 3000) { throw "pixel timeout at $x,$y" }
  }
  $watch.Stop()
  $values += $watch.Elapsed.TotalMilliseconds
}
$graphics.Dispose(); $bitmap.Dispose()
$sorted=$values | Sort-Object
function Percentile([double]$P) { return $sorted[[Math]::Round(($sorted.Count-1)*$P)] }
$result=[PSCustomObject]@{
  mode='release packaged app'; samples=$sorted.Count; x=$x; y=$y;
  scope='SendKeys n until first candidate highlight changes a real screen pixel; 1x1 GDI polling; UIA only outside timed region; includes OS injection';
  p50_ms=[Math]::Round((Percentile 0.50),6); p95_ms=[Math]::Round((Percentile 0.95),6);
  p99_ms=[Math]::Round((Percentile 0.99),6); max_ms=[Math]::Round($sorted[-1],6)
}
$result | ConvertTo-Json | Out-File -Encoding utf8 $Output

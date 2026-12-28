Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$build = Join-Path $PSScriptRoot '..\build-windows.ps1'
$previousChannel = $env:LINGXI_DICTIONARY_CHANNEL_URL
$previousPath = $env:PATH
try {
    foreach ($channel in @($null, '   ', 'relative/channel.json', 'http://example.invalid/channel.json')) {
        $env:LINGXI_DICTIONARY_CHANNEL_URL = $channel
        try {
            & $build
        }
        catch {
            if ($_.Exception.Message -notlike '*Set LINGXI_DICTIONARY_CHANNEL_URL to the published HTTPS dictionary channel*') { throw }
            continue
        }
        throw 'An invalid dictionary channel was accepted by the Windows build.'
    }

    # A structurally valid URL must not reach resource staging or packaging without tools.
    $env:LINGXI_DICTIONARY_CHANNEL_URL = 'https://example.invalid/channel.json'
    $env:PATH = ''
    $failure = $null
    $warnings = [Collections.Generic.List[string]]::new()
    try {
        & $build 3>&1 | ForEach-Object { $warnings.Add([string]$_) }
    }
    catch {
        $failure = $_.Exception.Message
    }
    if ($failure -notlike '*openssl was not found on PATH*') {
        throw "Expected an actionable OpenSSL preflight error; got: $failure"
    }
    if (-not ($warnings -like '*without the Lingxi system keyboard*')) {
        throw 'A build without a signed TSF payload must warn that the keyboard is missing.'
    }
}
finally {
    $env:LINGXI_DICTIONARY_CHANNEL_URL = $previousChannel
    $env:PATH = $previousPath
}
Write-Output 'Windows build rejects invalid dictionary channels and checks the OpenSSL test dependency before staging.'

$manifest = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\..\nsh.json') -Raw | ConvertFrom-Json
if ($manifest.name -cne 'lingxi' -or $manifest.id -cne 'dev.nsh.lingxi.desktop') {
    throw 'Windows packaging must use the lingxi product name without changing its install identity.'
}
$configure = Join-Path $PSScriptRoot '..\configure-windows-installer.ps1'
$temp = Join-Path ([IO.Path]::GetTempPath()) ('lingxi-installer-test-' + [Guid]::NewGuid())
$null = New-Item -ItemType Directory $temp
try {
    $recipe = Join-Path $temp 'lingxi.iss'
    $staged = New-Item -ItemType Directory -Path (Join-Path $temp 'lingxi')
    Set-Content (Join-Path $staged.FullName 'lingxi.exe') 'fixture'
    $payload = 'Source: "lingxi\*"; DestDir: "{app}"; Flags: recursesubdirs'
    $original = @('[Setup]', 'AppId=dev.nsh.lingxi.desktop', 'DefaultDirName={autopf}\lingxi',
        'PrivilegesRequired=lowest', 'CloseApplications=force', '[Files]', $payload, '[Code]')
    [IO.File]::WriteAllLines($recipe, $original)
    & $configure -RecipePath $recipe
    $expected = @('[Setup]', 'AppId=dev.nsh.lingxi.desktop', 'DefaultDirName={autopf}\lingxi',
        'PrivilegesRequired=admin', 'PrivilegesRequiredOverridesAllowed=dialog', 'UsePreviousPrivileges=no',
        'CloseApplications=no', '[Files]', $payload, '[Code]')
    $actual = [IO.File]::ReadAllLines($recipe)
    if (@($expected | Where-Object { $_ -cnotin $actual }).Count -ne 0) {
        throw 'The Inno recipe must let the user choose, default to all users, and preserve the payload.'
    }

    $changed = @($original -replace '^PrivilegesRequired=lowest$', 'PrivilegesRequired=poweruser')
    [IO.File]::WriteAllLines($recipe, $changed)
    $before = [IO.File]::ReadAllText($recipe)
    $failure = $null
    try { & $configure -RecipePath $recipe } catch { $failure = $_.Exception.Message }
    if ($failure -notlike '*Unexpected NSH Windows recipe*' -or [IO.File]::ReadAllText($recipe) -cne $before) {
        throw 'An unrecognized NSH recipe must fail without being rewritten.'
    }
}
finally {
    Remove-Item -LiteralPath $temp -Recurse
}
Write-Output 'Windows installer recipe defaults to all users with a current-user choice.'

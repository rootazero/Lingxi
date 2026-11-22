param([Parameter(Mandatory = $true)][string]$RecipePath)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$path = (Resolve-Path -LiteralPath $RecipePath).Path
$lines = [IO.File]::ReadAllLines($path)
$setup = [Array]::IndexOf($lines, '[Setup]')
$directory = [Array]::IndexOf($lines, 'DefaultDirName={autopf}\lingxi')
$privileges = [Array]::IndexOf($lines, 'PrivilegesRequired=lowest')
foreach ($key in @('DefaultDirName', 'PrivilegesRequired')) {
    if (@($lines -match "^$key=").Count -ne 1) {
        throw "Unexpected NSH Windows recipe: expected exactly one $key directive."
    }
}
if ($setup -lt 0 -or $directory -le $setup -or $privileges -le $setup -or
    @($lines -match '^(PrivilegesRequiredOverridesAllowed|UsePreviousPrivileges)=').Count -gt 0) {
    throw 'Unexpected NSH Windows recipe: review the install scope before shipping.'
}
$nextSection = $lines[($setup + 1)..([Math]::Max($directory, $privileges))] -match '^\['
if ($nextSection) { throw 'Unexpected NSH Windows recipe: scope directives must be in [Setup].' }

$lines[$privileges] = "PrivilegesRequired=admin`r`nPrivilegesRequiredOverridesAllowed=dialog`r`nUsePreviousPrivileges=no"
[IO.File]::WriteAllLines($path, $lines, [Text.UTF8Encoding]::new($true))

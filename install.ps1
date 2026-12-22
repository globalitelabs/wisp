# Copies Wisp to a permanent folder and adds (or with -Uninstall, removes) its Claude Code hooks.
param(
  [switch]$Uninstall,
  [switch]$StatusLine,  # also collect plan limits through the status line
  [switch]$NoAutoStart, # do not start Wisp with Windows
  [switch]$NoLaunch,    # do not start Wisp now
  [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'Wisp'),
  [string]$SettingsPath = (Join-Path $env:USERPROFILE '.claude\settings.json')
)
$ErrorActionPreference = 'Stop'

# Windows PowerShell by its full path, asked from Windows itself, so a program of the same
# name in a project folder can never run instead. With / it works in every shell.
$shell = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
$startup = [Environment]::GetFolderPath('Startup', 'DoNotVerify')
# Claude Code's settings are only touched when it is there. Unreadable settings stop here, unchanged.
$claude = Test-Path $(if ($Uninstall) { $SettingsPath } else { Split-Path $SettingsPath })
$settings = [pscustomobject]@{}
if (Test-Path $SettingsPath) {
  $text = Get-Content $SettingsPath -Raw -Encoding UTF8
  if ("$text".Trim()) {
    try { $settings = $text | ConvertFrom-Json } catch { throw "Claude Code's settings could not be read, so nothing was changed. Fix $SettingsPath first. $_" }
  }
  Copy-Item $SettingsPath "$SettingsPath.wisp-backup-$(Get-Date -Format yyyyMMdd-HHmmss)"
}
if (-not $settings.hooks) { $settings | Add-Member -NotePropertyName hooks -NotePropertyValue ([pscustomobject]@{}) -Force }

if (-not $Uninstall) {
  New-Item -ItemType Directory -Force $InstallDir | Out-Null
  foreach ($n in 'wisp.ps1', 'wisp-extras.ps1', 'wisp-hook.ps1', 'wisp-status.ps1', 'claude.path', 'openai.path', 'wisp.ico', 'install.ps1') {
    $from = Join-Path $PSScriptRoot $n; $to = Join-Path $InstallDir $n
    if ($from -ne $to) { Copy-Item $from $to -Force }
  }
}

$script = (Join-Path $InstallDir 'wisp-hook.ps1') -replace '\\', '/'
$run = "$($shell -replace '\\', '/') -NoProfile -ExecutionPolicy Bypass -File"
$command = "$run `"$script`""

$ours = '[\\/]wisp-hook\.ps1\b'   # with any path or way of starting it, so older entries are replaced too
foreach ($event in 'UserPromptSubmit', 'PreToolUse', 'PostToolUse', 'Notification', 'Stop', 'SessionEnd') {
  # keep every hook that is not ours, also one that shares a group with ours
  $keep = @(foreach ($group in $settings.hooks.$event) {
    if (-not $group) { continue }
    if (@($group.hooks.command) -match $ours) {
      $group.hooks = @($group.hooks | Where-Object { $_.command -notmatch $ours })
      if (-not $group.hooks.Count) { continue }
    }
    $group
  })
  if (-not $Uninstall) {
    $keep += [pscustomobject]@{ hooks = @([pscustomobject]@{ type = 'command'; command = $command; timeout = 10 }) }
  }
  if ($keep.Count) { $settings.hooks | Add-Member -NotePropertyName $event -NotePropertyValue $keep -Force }
  else { $settings.hooks.PSObject.Properties.Remove($event) }
}

$status = (Join-Path $InstallDir 'wisp-status.ps1') -replace '\\', '/'
# only a command that is Wisp's status line and nothing else is ours
$oursAlone = '^"?[^\s"&|;]*powershell(\.exe)?"?( -\w+( \w+)?)* -File "?[^"&|;]*[\\/]wisp-status\.ps1"?\s*$'
if ($Uninstall) {
  if ($settings.statusLine.command -match $oursAlone) { $settings.PSObject.Properties.Remove('statusLine') }
} elseif ($settings.statusLine.command -match $oursAlone) {
  $settings.statusLine.command = "$run `"$status`""   # ours from an earlier install: brought up to date
} elseif ($StatusLine) {
  if ($settings.statusLine) { Write-Warning 'You already have a status line, so it was left as it is.' }
  else { $settings | Add-Member -NotePropertyName statusLine -NotePropertyValue ([pscustomobject]@{ type = 'command'; command = "$run `"$status`"" }) -Force }
}

if (-not @($settings.hooks.PSObject.Properties).Count) { $settings.PSObject.Properties.Remove('hooks') }
if ($claude) { [IO.File]::WriteAllText($SettingsPath, ($settings | ConvertTo-Json -Depth 50), (New-Object Text.UTF8Encoding $false)) }
elseif (-not $Uninstall) { 'Claude Code was not found, so its hooks were not added. If you install it later, run this again.' }
if ($Uninstall -and -not $PSBoundParameters.ContainsKey('SettingsPath')) { Remove-Item (Join-Path $startup 'Wisp.lnk') -ErrorAction SilentlyContinue }
# start now and with Windows (skipped when a test settings file is given)
if (-not $Uninstall -and -not $PSBoundParameters.ContainsKey('SettingsPath')) {
  $start = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$(Join-Path $InstallDir 'wisp.ps1')`""
  # turned off in Wisp's menu: a reinstall leaves it off
  $off = try { (Get-Content (Join-Path $InstallDir 'settings.json') -Raw -ErrorAction Stop | ConvertFrom-Json).AutoStart -eq $false } catch { $false }
  if ($off) { 'Start with Windows is turned off in Wisp, so it was left off.' }
  if (-not $NoAutoStart -and -not $off) {
    New-Item -ItemType Directory -Force $startup | Out-Null
    $link = (New-Object -ComObject WScript.Shell).CreateShortcut((Join-Path $startup 'Wisp.lnk'))
    $link.TargetPath = $shell; $link.Arguments = $start; $link.WindowStyle = 7; $link.WorkingDirectory = $env:USERPROFILE
    $link.IconLocation = Join-Path $InstallDir 'wisp.ico'; $link.Save()
  }
  if (-not $NoLaunch) { Start-Process $shell -WindowStyle Hidden -WorkingDirectory $env:USERPROFILE -ArgumentList $start }
}
if ($Uninstall) { 'Wisp hooks removed.' } else { "Wisp installed in $InstallDir. New Claude Code sessions will report to it. If Wisp was already running, choose Reload Wisp in its menu." }

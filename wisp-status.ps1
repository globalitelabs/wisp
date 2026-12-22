# Claude Code status line: saves plan limits for the overlay and prints a short line.
param([string]$StateDir = (Join-Path $env:LOCALAPPDATA 'Wisp\state'))
try {
  $e = [Console]::In.ReadToEnd() | ConvertFrom-Json
  New-Item -ItemType Directory -Force $StateDir | Out-Null
  $parts = @('Wisp')
  if ($e.rate_limits) {
    $e.rate_limits | ConvertTo-Json -Compress | Set-Content (Join-Path $StateDir 'limits.json')
    if ($e.rate_limits.five_hour) { $parts += '5h {0:N0}% used' -f $e.rate_limits.five_hour.used_percentage }
    if ($e.rate_limits.seven_day) { $parts += '7d {0:N0}% used' -f $e.rate_limits.seven_day.used_percentage }
  }
  if ($e.session_id -match '^[\w-]+$' -and $e.context_window.context_window_size) {
    Set-Content (Join-Path $StateDir "$($e.session_id).ctx") $e.context_window.context_window_size
  }
  $parts -join ' | '
} catch { 'Wisp' }

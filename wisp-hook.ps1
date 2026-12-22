# Claude Code hook: records the session's state for the overlay. Never blocks Claude.
param([string]$StateDir = (Join-Path $env:LOCALAPPDATA 'Wisp\state'))
try {
  $e = [Console]::In.ReadToEnd() | ConvertFrom-Json
  $state = switch ($e.hook_event_name) {
    'UserPromptSubmit' { 'think' }
    'PreToolUse'       { 'tool' }
    'PostToolUse'      { 'think' }
    'Notification'     { if ($e.notification_type -eq 'idle_prompt') { 'done' } else { 'wait' } }
    'Stop'             { 'done' }
    'SessionEnd'       { 'ended' }
  }
  if ($state -and $e.session_id -match '^[\w-]+$') {
    New-Item -ItemType Directory -Force $StateDir | Out-Null
    @{ state = $state } | ConvertTo-Json -Compress | Set-Content (Join-Path $StateDir "$($e.session_id).json")

    # Remember which window this session lives in, so a click on its orb can bring it up.
    if ($e.hook_event_name -eq 'UserPromptSubmit' -or $e.hook_event_name -eq 'Notification') {
      $id = $PID
      for ($i = 0; $i -lt 10 -and $id; $i++) {
        $p = Get-Process -Id $id -ErrorAction SilentlyContinue
        if (-not $p -or $p.ProcessName -eq 'explorer') { break }
        if ($i -gt 0 -and $p.MainWindowHandle -ne 0) {
          Set-Content (Join-Path $StateDir "$($e.session_id).win") $id
          break
        }
        $id = (Get-CimInstance Win32_Process -Filter "ProcessId=$id").ParentProcessId
      }
    }
  }
} catch { }
exit 0

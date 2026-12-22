#Requires -Version 5.1
#Requires -PSEdition Desktop
# Wisp: floating orbs for your AI coding sessions. Reads local files only, no network.
param(
  [string]$LogRoot = (Join-Path $env:USERPROFILE '.claude\projects'),
  [string]$StateDir = (Join-Path $env:LOCALAPPDATA 'Wisp\state'),
  [int]$ActiveMinutes = 30,
  [double]$RestOpacity = 0.3,  # how visible an orb is until you hover it
  [string]$Snapshot,   # render one frame to this PNG, then exit
  [switch]$Expand,     # with -Snapshot: check that hovering does not change the size
  [string]$CodexRoot = (Join-Path $env:USERPROFILE '.codex\sessions'),
  [double]$Size = 0.75,       # overall size of the row
  [switch]$Demo,       # show one made-up orb for every mood
  [switch]$List,       # print detected sessions, then exit
  [switch]$Hidden,     # start hidden, with only the notification area icon
  [switch]$Reload      # used by Reload: wait for the copy it replaces to close
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

$colors = @{ idle='#8b93c9'; sleep='#5a608c'; think='#8f7bff'; tool='#35d0c0'; turbo='#ff7ad9'; stuck='#ff6b7d'; wait='#ffb53d'; done='#7ee081'; open='#7fa8ff' }
$labels = @{ idle='Idle'; sleep='Asleep'; think='Thinking'; tool='Running a tool'; turbo='Full throttle'; stuck='Struggling'; wait='Needs you'; done='Done'; open='Open' }

function Read-Tail([string]$path) {
  $fs = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite')
  try {
    $start = [Math]::Max(0, $fs.Length - 262144)
    [void]$fs.Seek($start, 'Begin')
    $text = (New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8)).ReadToEnd()
  } finally { $fs.Dispose() }
  $lines = $text -split "`n"
  if ($start -gt 0) { $lines = $lines | Select-Object -Skip 1 }
  $lines
}

# Only counts, names of tools, token numbers and times are kept. Message text,
# commands, file paths and tool output are never stored or shown.
$script:cache = @{}
function Get-Stats($file) {
  Use-File $file
  $key = "$($file.FullName)|$($file.LastWriteTimeUtc.Ticks)"
  $hit = $script:cache[$file.FullName]
  if ($hit -and $hit.Key -eq $key) { return $hit }
  $st = @{ Key = $key; Cwd = $null; Branch = $null; Model = $null; Used = 0; Cached = 0; Type = $null; Stop = $null
           Tool = $null; ToolTimes = @(); Outputs = @{}; Errors = 0 }
  foreach ($line in (Read-Tail $file.FullName)) {
    try { $e = $line | ConvertFrom-Json } catch { continue }
    if (-not $e -or $e.isSidechain) { continue }
    if ($e.cwd) { $st.Cwd = $e.cwd }
    if ($e.gitBranch) { $st.Branch = $e.gitBranch }
    if ($e.type -ne 'user' -and $e.type -ne 'assistant') { continue }
    $st.Type = $e.type; $st.Stop = $e.message.stop_reason; $st.Tool = $null
    $at = $null; if ($e.timestamp) { $at = ([DateTimeOffset]$e.timestamp).UtcDateTime }
    foreach ($c in @($e.message.content)) {
      if ($c.type -eq 'tool_use') { $st.Tool = "$($c.name)"; if ($at) { $st.ToolTimes += $at } }
      # errors in a row: a success clears the count
      if ($c.type -eq 'tool_result') { if ($c.is_error) { $st.Errors++ } else { $st.Errors = 0 } }
    }
    $u = $e.message.usage
    if ($u) {
      $st.Model = $e.message.model
      $st.Cached = [int]$u.cache_read_input_tokens
      $st.Used = [int]$u.input_tokens + $st.Cached + [int]$u.cache_creation_input_tokens + [int]$u.output_tokens
      # one reply spans several lines, so count each message once
      if ($at -and $e.message.id) { $st.Outputs[$e.message.id] = @($at, [int]$u.output_tokens) }
    }
  }
  $script:cache[$file.FullName] = $st
  $st
}

function Get-Limits {
  try {
    $l = Get-Content (Join-Path $StateDir 'limits.json') -Raw -ErrorAction Stop | ConvertFrom-Json
    foreach ($w in $l.five_hour, $l.seven_day) { if ($w) { [void][long]$w.resets_at; [void][double]$w.used_percentage } }   # damaged: act as if there are none
    $l
  } catch { }
}

# Codex (ChatGPT) logs carry token counts and plan limits. As above, only
# counts, tool names, token numbers, times, folder and branch are kept.
function Get-CodexStats($file) {
  Use-File $file
  $key = "$($file.FullName)|$($file.LastWriteTimeUtc.Ticks)"
  $hit = $script:cache[$file.FullName]
  if ($hit -and $hit.Key -eq $key) { return $hit }
  $st = @{ Key = $key; Skip = $false; Cwd = $null; Branch = $null; Model = $null; State = 'done'; Tool = $null
           Used = 0; Window = 0; Cached = 0; ToolTimes = @(); Outputs = @(); Limits = $null }
  try {
    $meta = (Get-Content -LiteralPath $file.FullName -TotalCount 1 -Encoding UTF8 | ConvertFrom-Json).payload
    $st.Cwd = $meta.cwd; $st.Branch = $meta.git.branch
    $st.Skip = [bool]$meta.source.subagent
  } catch { }
  foreach ($line in (Read-Tail $file.FullName)) {
    try { $e = $line | ConvertFrom-Json } catch { continue }
    $p = $e.payload
    if (-not $p) { continue }
    $at = $null; if ($e.timestamp) { $at = ([DateTimeOffset]$e.timestamp).UtcDateTime }
    if ($e.type -eq 'turn_context') { if ($p.cwd) { $st.Cwd = $p.cwd }; $st.Model = $p.model }
    switch -Regex ($p.type) {
      '^task_started$' { $st.State = 'think' }
      '^task_complete$' { $st.State = 'done' }
      '^turn_aborted$' { $st.State = 'idle' }
      '^(function|custom_tool)_call$' { $st.State = 'tool'; $st.Tool = "$($p.name)"; if ($at) { $st.ToolTimes += $at } }
      '^(function|custom_tool)_call_output$' { $st.State = 'think' }
      '^token_count$' {
        if ($p.rate_limits) { $st.Limits = $p.rate_limits }
        $u = $p.info.last_token_usage
        if ($u) {
          $st.Used = [long]$u.total_tokens; $st.Window = [long]$p.info.model_context_window
          $st.Cached = $(if ($u.input_tokens) { [int](100 * $u.cached_input_tokens / $u.input_tokens) } else { 0 })
          if ($at) { $st.Outputs += ,@($at, [int]$u.output_tokens) }
        }
      }
    }
  }
  $script:cache[$file.FullName] = $st
  $st
}

# Codex names its two windows primary and secondary.
function ConvertTo-Limits($r) {
  if (-not $r) { return $null }
  $out = @{}
  foreach ($pair in @(@('five_hour', $r.primary), @('seven_day', $r.secondary))) {
    if ($pair[1]) { $out[$pair[0]] = [pscustomobject]@{ used_percentage = $pair[1].used_percent; resets_at = $pair[1].resets_at; window_minutes = $pair[1].window_minutes } }
  }
  [pscustomobject]$out
}

function Test-Limits($limits) {
  $epoch = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  $low = $false; $soon = $false
  foreach ($w in $limits.five_hour, $limits.seven_day) {
    if (-not $w -or [long]$w.resets_at -le $epoch) { continue }
    if ($w.used_percentage -ge 90) { $low = $true }
    if ([long]$w.resets_at - $epoch -le 900) { $soon = $true }
  }
  @{ Low = $low; Soon = $soon }
}

function Get-CodexSessions {
  if (-not (Test-Path $CodexRoot)) { return }
  $now = (Get-Date).ToUniversalTime()
  $files = Get-ChildItem $CodexRoot -Recurse -Filter *.jsonl -File |
    Where-Object { $_.LastWriteTimeUtc -gt $now.AddMinutes(-$ActiveMinutes) } | Sort-Object CreationTimeUtc, Name | Select-Object -Last 4
  $newest = $null; $newestAt = $null
  foreach ($f in @($files | Sort-Object LastWriteTimeUtc -Descending)) {
    try { $st = Get-CodexStats $f } catch { continue }
    if ($st.Limits) { $newest = $st.Limits; $newestAt = $f.LastWriteTime; break }
  }
  foreach ($f in $files) {
    try { $st = Get-CodexStats $f } catch { continue }   # locked or damaged: leave it out this time
    if ($st.Skip) { continue }
    $age = ($now - $f.LastWriteTimeUtc).TotalSeconds
    $state = $st.State
    $calls = @($st.ToolTimes | Where-Object { ($now - $_).TotalSeconds -le 60 }).Count
    if (($state -eq 'think' -or $state -eq 'tool') -and $calls -ge 6) { $state = 'turbo' }
    if ($state -eq 'done' -and $age -gt 120) { $state = 'idle' }
    if ($state -eq 'idle' -and $age -gt 600) { $state = 'sleep' }
    $out = 0; foreach ($o in $st.Outputs) { if (($now - $o[0]).TotalMinutes -le 5) { $out += $o[1] } }
    $window = if ($st.Window) { $st.Window } else { 200000 }
    $left = [Math]::Max(0, [int](100 - 100 * $st.Used / $window))
    $limits = ConvertTo-Limits $newest
    $flags = Test-Limits $limits
    [pscustomobject]@{
      Id = $f.BaseName; Source = 'codex'; Limits = $limits; LimitsAt = $newestAt
      Project = $(if ($st.Cwd) { Split-Path $st.Cwd -Leaf } else { 'codex' })
      Branch = $st.Branch; Model = $st.Model; State = $state; Used = $st.Used; Window = $window; Left = $left
      Low = ($left -lt 15 -or $flags.Low); Soon = $flags.Soon
      Tool = $st.Tool; Calls = $calls; Rate = [int]($out / 5); Errors = 0; CachedShare = $st.Cached
      Minutes = [int]($now - $f.CreationTimeUtc).TotalMinutes; Outputs = $st.Outputs
    }
  }
}

function Get-DemoSessions {
  $i = 0
  foreach ($m in 'idle','sleep','think','tool','turbo','stuck','wait','done','low','reset') {
    $i++
    $mood = if ($m -eq 'low') { 'think' } elseif ($m -eq 'reset') { 'idle' } else { $m }
    [pscustomobject]@{ Id = "demo$i"; Source = $(if ($m -eq 'tool') { 'codex' } else { 'claude' }); Project = "demo-$m"; Branch = 'main'; Model = 'demo'; State = $mood
      Used = 50000; Window = 200000; Left = $(if ($m -eq 'low') { 8 } else { 75 }); Low = ($m -eq 'low'); Soon = ($m -eq 'reset')
      Tool = 'Bash'; Calls = 7; Rate = 1200; CachedShare = 80; Errors = 0; Minutes = 42 }
  }
}

function Get-Sessions {
  if ($Demo) { Get-DemoSessions; return }
  $script:live = @{}
  $logged = @(Get-LoggedSessions)
  $logged
  Get-AppSessions $logged
  Get-GeminiAppSession
}

function Get-LoggedSessions {
  if (Test-Allowed 'Codex') { Get-CodexSessions }
  if (Test-Allowed 'Gemini') { Get-GeminiSessions }
  if (-not (Test-Allowed 'Claude') -or -not (Test-Path $LogRoot)) { return }
  $now = (Get-Date).ToUniversalTime()
  $since = $now.AddMinutes(-$ActiveMinutes)
  $files = Get-ChildItem $LogRoot -Directory | ForEach-Object { Get-ChildItem $_.FullName -Filter *.jsonl -File } |
    Where-Object { $_.LastWriteTimeUtc -gt $since } | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 8 | Sort-Object CreationTimeUtc, Name

  $limits = Get-Limits
  $epoch = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  $limitLow = $false; $soon = $false
  foreach ($w in $limits.five_hour, $limits.seven_day) {
    if (-not $w -or [long]$w.resets_at -le $epoch) { continue }
    if ($w.used_percentage -ge 90) { $limitLow = $true }
    if ([long]$w.resets_at - $epoch -le 900) { $soon = $true }
  }

  foreach ($f in $files) {
    try { $st = Get-Stats $f } catch { continue }
    if (-not $st.Type) { continue }
    $age = ($now - $f.LastWriteTimeUtc).TotalSeconds
    $state = 'think'
    if ($st.Type -eq 'assistant') {
      if ($st.Tool) { $state = 'tool' } elseif ($st.Stop -eq 'end_turn') { $state = 'done' }
    }

    # A hook event newer than the log wins. Only hooks can report "needs you".
    $hookFile = Join-Path $StateDir ($f.BaseName + '.json')
    if (Test-Path $hookFile) {
      try {
        $hk = Get-Content $hookFile -Raw | ConvertFrom-Json
        if ((Get-Item $hookFile).LastWriteTimeUtc -ge $f.LastWriteTimeUtc.AddSeconds(-2)) { if ($hk.state -in 'think', 'tool', 'wait', 'done', 'ended') { $state = $hk.state } }
      } catch { }
    }
    if ($state -eq 'ended') { continue }
    if ($state -eq 'done' -and $age -gt 120) { $state = 'idle' }

    $calls = @($st.ToolTimes | Where-Object { ($now - $_).TotalSeconds -le 60 }).Count
    if ($state -eq 'think' -or $state -eq 'tool') {
      if ($st.Errors -ge 3) { $state = 'stuck' } elseif ($calls -ge 6) { $state = 'turbo' }
    }
    if ($state -eq 'idle' -and $age -gt 600) { $state = 'sleep' }

    $out = 0; foreach ($o in $st.Outputs.Values) { if (($now - $o[0]).TotalMinutes -le 5) { $out += $o[1] } }

    # Context window size is not in the log, so this is an estimate.
    $window = 200000; if ($st.Used -gt $window) { $window = 1000000 }
    $ctx = Join-Path $StateDir ($f.BaseName + '.ctx')
    if (Test-Path $ctx) { try { $size = [int](Get-Content $ctx -Raw); if ($size -gt 0) { $window = $size } } catch { } }
    $left = [Math]::Max(0, [int](100 - 100 * $st.Used / $window))
    [pscustomobject]@{
      Id = $f.BaseName; Source = 'claude'; Project = $(if ($st.Cwd) { Split-Path $st.Cwd -Leaf } else { $f.Directory.Name })
      Branch = $st.Branch; Model = $st.Model; State = $state; Used = $st.Used; Window = $window; Left = $left
      Low = ($left -lt 15 -or $limitLow); Soon = $soon
      Tool = $st.Tool; Calls = $calls; Rate = [int]($out / 5); Errors = $st.Errors
      CachedShare = $(if ($st.Used) { [int](100 * $st.Cached / $st.Used) } else { 0 })
      Minutes = [int]($now - $f.CreationTimeUtc).TotalMinutes; Outputs = @($st.Outputs.Values)
    }
  }
}

. (Join-Path $PSScriptRoot 'wisp-extras.ps1')
if ($List) { Get-Sessions | Format-Table Project, State, Left, Used, Model -AutoSize; return }

# One copy per Windows user, whichever folder or shortcut it is started from. The second
# name is the one earlier versions hold. Demo mode has its own, so it never gets in the way.
$user = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$names = if ($Demo) { , "Global\WispDemo-$user" } else { "Global\Wisp-$user", 'WispOverlay' }
$showEvent = New-Object Threading.EventWaitHandle($false, 'AutoReset', $(if ($Demo) { 'WispDemoShow' } else { 'WispShow' }))
$script:locks = @()
function Enter-Single([int]$wait) {
  foreach ($name in $names) {
    $lock = New-Object Threading.Mutex($false, $name)
    $mine = try { $lock.WaitOne($wait) } catch { $_.Exception.GetBaseException() -is [Threading.AbandonedMutexException] }   # its last owner crashed
    if (-not $mine) { Exit-Single; return $false }
    $script:locks += $lock
  }
  $true
}
function Exit-Single { foreach ($lock in $script:locks) { try { $lock.ReleaseMutex() } catch { } }; $script:locks = @() }
if (-not $Snapshot) {
  if (-not (Enter-Single $(if ($Reload) { 15000 } else { 0 }))) { [void]$showEvent.Set(); return }   # bring the running one up instead
  [Environment]::CurrentDirectory = $env:USERPROFILE   # never keep the folder it was started from in use
}

function Brush([string]$hex) { New-Object Windows.Media.SolidColorBrush ([Windows.Media.ColorConverter]::ConvertFromString($hex)) }

# Claude mark path from @lobehub/icons-static-svg (MIT); the mark belongs to Anthropic.
$logoFile = Join-Path $PSScriptRoot 'claude.path'
$logo = [Windows.Media.Geometry]::Parse((Get-Content $logoFile -Raw).Trim())

$openaiLogo = [Windows.Media.Geometry]::Parse((Get-Content (Join-Path $PSScriptRoot 'openai.path') -Raw).Trim())

# Percent left of a plan window, or $null when nothing was reported.
function Get-Left($w) {
  if (-not $w) { return $null }
  if ([long]$w.resets_at -le [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) { return 100 }
  [Math]::Max(0, 100 - [double]$w.used_percentage)
}

# The two rings: 5-hour and weekly limit left.
function Get-Rings($s) {
  $l = if ($Demo) { [pscustomobject]@{ five_hour = [pscustomobject]@{ used_percentage = $(if ($s.Low) { 93 } else { 25 }); resets_at = 9999999999 }
                                       seven_day = [pscustomobject]@{ used_percentage = 40; resets_at = 9999999999 } } }
       elseif ($s.Source -eq 'codex') { $s.Limits } elseif ($s.Source -eq 'claude') { Get-Limits }
  # share of each window still to go, in percent: 5-hour, then weekly
  $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  $bars = foreach ($pair in @(@($l.five_hour, 18000, 8100), @($l.seven_day, 604800, 550000))) {
    if (-not $pair[0]) { -1; continue }
    $togo = if ($Demo) { $pair[2] } else { [long]$pair[0].resets_at - $now }
    if ($togo -le 0) { -1 } else { [int][Math]::Min(100, 100 * $togo / $(if ($pair[0].window_minutes) { 60 * $pair[0].window_minutes } else { $pair[1] })) }
  }
  @{ Five = Get-Left $l.five_hour; Week = Get-Left $l.seven_day; Bars = @($bars) }
}

function New-Arc([double]$percent, [double]$r = 29) {
  $p = [Math]::Min(99.9, [Math]::Max(0.1, $percent))
  $a = $p / 100 * 2 * [Math]::PI
  $large = [int]($p -gt 50)
  $inv = [Globalization.CultureInfo]::InvariantCulture
  [Windows.Media.Geometry]::Parse([string]::Format($inv, 'M 32,{3} A {4},{4} 0 {0} 1 {1},{2}', $large, (32 + $r * [Math]::Sin($a)), (32 - $r * [Math]::Cos($a)), (32 - $r), $r))
}

Add-Type -Name Win -Namespace Wisp -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(System.IntPtr h);
[DllImport("user32.dll")] public static extern bool ShowWindowAsync(System.IntPtr h, int cmd);
[DllImport("user32.dll")] public static extern bool IsIconic(System.IntPtr h);
'@

# Brings up the app the session runs in (terminal, editor or Claude desktop).
function Open-Tool([string]$id, [string]$source, [string]$project) {
  $target = $null
  if ($source -eq 'codex') { $target = Get-Process codex, ChatGPT -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1 }
  if ($source -eq 'gemini-app') { $target = Get-GeminiApp }
  $file = Join-Path $StateDir "$id.win"
  if (Test-Path $file) {
    $target = Get-Process -Id ([int](Get-Content $file -Raw)) -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 }
  }
  # no window recorded yet: fall back to the Claude desktop app
  if (-not $target -and $source -eq 'claude') { $target = Get-Process claude -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1 }
  if (-not $target) { return }
  $hwnd = $target.MainWindowHandle
  if ([Wisp.Win]::IsIconic($hwnd)) { [void][Wisp.Win]::ShowWindowAsync($hwnd, 9) }
  [void][Wisp.Win]::SetForegroundWindow($hwnd)
  if ($source -ne 'gemini-app') { try { Select-Tab $hwnd $project } catch { } }
}

function Format-Window([string]$name, $w) {
  if ($w.window_minutes) {   # Codex says how long each window is
    $name = switch ([int]$w.window_minutes) { 10080 { 'Weekly limit' } default { if ($_ -ge 1440) { "$([int]($_ / 1440))-day limit" } else { "$([int]($_ / 60))-hour limit" } } }
  }
  if (-not $w) { return "$($name): not reported" }
  $span = [DateTimeOffset]::FromUnixTimeSeconds([long]$w.resets_at) - [DateTimeOffset]::UtcNow
  if ($span.TotalSeconds -le 0) { return "$($name): has reset since last report" }
  $in = if ($span.TotalDays -ge 1) { '{0}d {1}h' -f $span.Days, $span.Hours } else { '{0}h {1}m' -f $span.Hours, $span.Minutes }
  "{0}: {1:N0}% left, resets in {2}" -f $name, (100 - $w.used_percentage), $in
}

function Get-LimitText($source, $limits, $at) {
  if ($source -eq 'gemini-app') { return '' }   # its card already says so
  if ($source -eq 'gemini') { return 'Gemini does not record plan limits locally' }
  if ($source -eq 'codex') {
    if (-not $limits) { return 'Plan limits: not in this session yet' }
    $l = $limits
  } else {
    $file = Join-Path $StateDir 'limits.json'
    if (-not (Test-Path $file)) { return 'Claude plan limits: only Claude Code in a terminal reports them; the desktop app does not' }
    try { $l = Get-Content $file -Raw | ConvertFrom-Json } catch { return 'Plan limits: unreadable' }
    $at = (Get-Item $file).LastWriteTime
  }
  (@(if ($l.five_hour) { Format-Window '5-hour limit' $l.five_hour }; if ($l.seven_day) { Format-Window 'Weekly limit' $l.seven_day }) -join "`n") +
    "`nAs of " + $at.ToString('g') + (@(Get-ForecastText $l | ForEach-Object { "`n$_" }) -join '')
}

# The longer the pointer stays, the bigger the orb gets and the more it shows.
# Nothing here changes layout, so the window never resizes or moves on hover.
function Set-Scale($panel, $animation) {
  $scale = $panel.Tag.Orb.RenderTransform
  $scale.BeginAnimation([Windows.Media.ScaleTransform]::ScaleXProperty, $animation)
  $scale.BeginAnimation([Windows.Media.ScaleTransform]::ScaleYProperty, $animation)
}

function Show-Details($panel) {
  $panel.Opacity = 1
  $panel.Tag.More.Text = Get-LimitText $panel.Tag.Source $panel.Tag.Limits $panel.Tag.LimitsAt
  Set-Scale $panel (New-Object Windows.Media.Animation.DoubleAnimation(1.0, 1.35, [Windows.Duration][TimeSpan]::FromSeconds(1.8)))
  $fade = New-Object Windows.Media.Animation.DoubleAnimation(0.0, 1.0, [Windows.Duration][TimeSpan]::FromSeconds(0.4))
  $fade.BeginTime = [TimeSpan]::FromSeconds(0.8)
  $panel.Tag.More.Opacity = 0
  $panel.Tag.More.BeginAnimation([Windows.UIElement]::OpacityProperty, $fade)
  $card = Open-Popup $panel.Tag.Popup $panel
  Start-Dwell $panel
  $script:dwell.Card = $card
}

function Hide-Details($panel) {
  $panel.Opacity = $panel.Tag.Rest
  $panel.Tag.Popup.IsOpen = $false
  Set-Scale $panel $null
  Stop-Dwell
}

function Seconds([double]$s) { [Windows.Duration][TimeSpan]::FromSeconds($s) }

function Start-Loop($target, $property, $animation) {
  $animation.RepeatBehavior = [Windows.Media.Animation.RepeatBehavior]::Forever
  [Windows.Media.Animation.Timeline]::SetDesiredFrameRate($animation, 24)
  $target.BeginAnimation($property, $animation)
}

# A light that goes out for an instant, like a wisp. Each orb blinks at its own moment.
function Start-Blink($target, [double]$every) {
  $a = New-Object Windows.Media.Animation.DoubleAnimationUsingKeyFrames
  $a.Duration = Seconds $every
  $at = Get-Random -Minimum 0.2 -Maximum ($every - 0.5)
  foreach ($k in @(@(0, 1), @($at, 1), @(($at + 0.09), 0.15), @(($at + 0.2), 1))) {
    $a.KeyFrames.Add((New-Object Windows.Media.Animation.LinearDoubleKeyFrame $k[1], ([Windows.Media.Animation.KeyTime][TimeSpan]::FromSeconds($k[0])))) | Out-Null
  }
  Start-Loop $target ([Windows.UIElement]::OpacityProperty) $a
}

# Small sparks circling the orb.
function Add-Sparks($grid, [int]$count, [double]$period, [string]$color) {
  for ($i = 0; $i -lt $count; $i++) {
    $layer = New-Object Windows.Controls.Canvas
    $layer.Width = 64; $layer.Height = 64
    $dot = New-Object Windows.Shapes.Ellipse
    $size = 6 - ($i % 2) * 2
    $dot.Width = $size; $dot.Height = $size; $dot.Fill = Brush $color
    [Windows.Controls.Canvas]::SetLeft($dot, 32 - $size / 2); [Windows.Controls.Canvas]::SetTop($dot, -2)
    $layer.Children.Add($dot) | Out-Null
    $layer.RenderTransform = New-Object Windows.Media.RotateTransform 0, 32, 32
    $grid.Children.Add($layer) | Out-Null
    $from = 360 * $i / $count
    Start-Loop $layer.RenderTransform ([Windows.Media.RotateTransform]::AngleProperty) (New-Object Windows.Media.Animation.DoubleAnimation($from, ($from + 360), (Seconds $period)))
  }
}

function Start-Mood($grid, $core, $mark, $arc, $s) {
  if ($s.State -eq 'open') { return }   # nothing is known about what it is doing
  $core.RenderTransformOrigin = New-Object Windows.Point 0.5, 0.5
  $core.RenderTransform = New-Object Windows.Media.ScaleTransform 1, 1
  # breathing speed and depth tell how busy it is
  $beat = @{ sleep=@(3.5,0.82); idle=@(2.4,0.92); think=@(1.0,0.88); tool=@(0.7,0.92); turbo=@(0.25,0.86); stuck=@(0.5,0.9); wait=@(0.45,0.8); done=@(1.8,1.08) }[$s.State]
  foreach ($p in [Windows.Media.ScaleTransform]::ScaleXProperty, [Windows.Media.ScaleTransform]::ScaleYProperty) {
    $a = New-Object Windows.Media.Animation.DoubleAnimation(1.0, $beat[1], (Seconds $beat[0])); $a.AutoReverse = $true
    Start-Loop $core.RenderTransform $p $a
  }
  if ($s.State -eq 'sleep') { $core.Opacity = 0.55; $mark.Opacity = 0.5 }
  else { Start-Blink $mark $(if ($s.State -eq 'turbo') { 1.2 } elseif ($s.State -eq 'idle') { 6 } else { 3 }) }

  switch ($s.State) {
    'think' { Add-Sparks $grid 1 2.4 '#d9d2ff' }
    'tool'  { Add-Sparks $grid 2 1.4 '#c8fff6' }
    'turbo' { Add-Sparks $grid 4 0.7 '#ffffff' }
    'done'  { Add-Sparks $grid 3 5 '#d8ffd9' }
    'sleep' {
      $z = New-Object Windows.Controls.TextBlock
      $z.Text = 'z z'; $z.FontSize = 11; $z.Foreground = Brush '#c9cdf0'; $z.HorizontalAlignment = 'Right'; $z.VerticalAlignment = 'Top'
      $grid.Children.Add($z) | Out-Null
      $a = New-Object Windows.Media.Animation.DoubleAnimation(1.0, 0.1, (Seconds 2)); $a.AutoReverse = $true
      Start-Loop $z ([Windows.UIElement]::OpacityProperty) $a
    }
    'wait' {
      $ring = New-Object Windows.Shapes.Ellipse
      $ring.Stroke = Brush '#ffb53d'; $ring.StrokeThickness = 2
      $ring.RenderTransformOrigin = New-Object Windows.Point 0.5, 0.5
      $ring.RenderTransform = New-Object Windows.Media.ScaleTransform 1, 1
      $grid.Children.Add($ring) | Out-Null
      foreach ($p in [Windows.Media.ScaleTransform]::ScaleXProperty, [Windows.Media.ScaleTransform]::ScaleYProperty) {
        Start-Loop $ring.RenderTransform $p (New-Object Windows.Media.Animation.DoubleAnimation(0.8, 1.35, (Seconds 1.1)))
      }
      Start-Loop $ring ([Windows.UIElement]::OpacityProperty) (New-Object Windows.Media.Animation.DoubleAnimation(1.0, 0.0, (Seconds 1.1)))
    }
    'stuck' {
      $mark.RenderTransform = New-Object Windows.Media.TranslateTransform
      $a = New-Object Windows.Media.Animation.DoubleAnimation(-2.5, 2.5, (Seconds 0.09)); $a.AutoReverse = $true
      Start-Loop $mark.RenderTransform ([Windows.Media.TranslateTransform]::XProperty) $a
    }
  }
  if ($s.Low) {   # almost out of context or plan limit
    $arc.Stroke = Brush '#ff4d5e'
    $a = New-Object Windows.Media.Animation.DoubleAnimation(1.0, 0.15, (Seconds 0.35)); $a.AutoReverse = $true
    Start-Loop $arc ([Windows.UIElement]::OpacityProperty) $a
  }
  if ($s.Soon) { Add-Sparks $grid 3 1.8 '#ffd76a' }   # limit resets within 15 minutes
}

function New-Orb($s) {
  $panel = New-Object Windows.Controls.StackPanel
  $panel.Width = 84  # fixed, so a change of state never shifts the row
  $grid = New-Object Windows.Controls.Grid
  $grid.Width = 64; $grid.Height = 64; $grid.Margin = '0,24,0,4'  # headroom to grow into
  $grid.RenderTransformOrigin = New-Object Windows.Point 0.5, 1
  $grid.RenderTransform = New-Object Windows.Media.ScaleTransform 1, 1

  $track = New-Object Windows.Shapes.Ellipse
  $track.Margin = '1'; $track.Stroke = Brush '#40FFFFFF'; $track.StrokeThickness = 4; $track.Fill = Brush '#E612142A'
  $arc = New-Object Windows.Shapes.Path
  # outer ring: 5-hour limit. Without limit data it shows context left instead.
  $rings = Get-Rings $s
  $outer = if ($null -ne $rings.Five) { $rings.Five } else { $s.Left }
  $arc.StrokeThickness = 4
  if ($s.State -ne 'open') { $arc.Data = New-Arc $outer }
  $arc.Stroke = if ($outer -le 10) { Brush '#ff4d5e' } else { Brush $colors[$s.State] }

  $core = New-Object Windows.Shapes.Ellipse
  $core.Width = 40; $core.Height = 40; $core.Fill = Brush $(if ($s.Source -eq 'codex') { '#10a37f' } elseif ($s.Source -like 'gemini*') { '#4285f4' } else { '#d97757' })
  $glow = New-Object Windows.Media.Effects.DropShadowEffect
  $glow.ShadowDepth = 0; $glow.BlurRadius = 18; $glow.Color = [Windows.Media.ColorConverter]::ConvertFromString($colors[$s.State])
  $core.Effect = $glow

  $mark = New-Object Windows.Shapes.Path
  $mark.Data = $(if ($s.Source -eq 'codex') { $openaiLogo } elseif ($s.Source -like 'gemini*') { [Windows.Media.Geometry]::Parse('M12,0 Q13,11 24,12 Q13,13 12,24 Q11,13 0,12 Q11,11 12,0 Z') } else { $logo }); $mark.Fill = Brush '#FFFFFF'; $mark.Stretch = 'Uniform'; $mark.Width = 24; $mark.Height = 24
  $grid.Children.Add($track) | Out-Null; $grid.Children.Add($arc) | Out-Null
  $grid.Children.Add($core) | Out-Null; $grid.Children.Add($mark) | Out-Null
  if ($null -ne $rings.Week) {   # inner ring: weekly limit
    $rail = New-Object Windows.Shapes.Ellipse
    $rail.Width = 51; $rail.Height = 51; $rail.Stroke = Brush '#26FFFFFF'; $rail.StrokeThickness = 3
    $week = New-Object Windows.Shapes.Path
    $week.StrokeThickness = 3; $week.Data = New-Arc $rings.Week 24
    $week.Stroke = Brush $(if ($rings.Week -le 10) { '#ff4d5e' } else { '#f2f3ff' })
    $grid.Children.Add($rail) | Out-Null; $grid.Children.Add($week) | Out-Null
  }

  # a gold dot on each ring marks the time left until its reset (exact times on hover).
  # Ring reaching past its dot means the limit should last.
  $dots = New-Object Windows.Controls.Canvas
  $dots.Width = 64; $dots.Height = 64
  $i = 0
  foreach ($value in $rings.Bars) {
    $r = if ($i -eq 0) { 29 } else { 24 }
    $i++
    if ($value -lt 0) { continue }
    $angle = $value / 100 * 2 * [Math]::PI
    $dot = New-Object Windows.Shapes.Ellipse
    $dot.Width = 7; $dot.Height = 7; $dot.Fill = Brush '#ffd76a'; $dot.Stroke = Brush '#12142a'; $dot.StrokeThickness = 1.5
    [Windows.Controls.Canvas]::SetLeft($dot, 32 + $r * [Math]::Sin($angle) - 3.5)
    [Windows.Controls.Canvas]::SetTop($dot, 32 - $r * [Math]::Cos($angle) - 3.5)
    $dots.Children.Add($dot) | Out-Null
  }
  $grid.Children.Add($dots) | Out-Null

  $mark.RenderTransform = New-Object Windows.Media.TranslateTransform
  Start-Mood $grid $core $mark $arc $s

  $panel.Children.Add($grid) | Out-Null
  $panel.Background = Brush '#01000000'
  $panel.VerticalAlignment = 'Bottom'
  $panel.RenderTransform = New-Object Windows.Media.TranslateTransform
  $panel.Cursor = [Windows.Input.Cursors]::Hand

  # hover card: basics at once, limits and resets after a moment
  $card = New-Object Windows.Controls.Border
  $card.CornerRadius = 10; $card.Background = Brush '#F212142A'; $card.Padding = '10,7,10,8'; $card.Margin = '0,0,0,2'
  $card.Width = 200
  $lines = New-Object Windows.Controls.StackPanel
  $basic = New-Object Windows.Controls.TextBlock
  $more = New-Object Windows.Controls.TextBlock
  foreach ($t in $basic, $more) { $t.Foreground = Brush '#e8eaff'; $t.FontSize = 11; $t.TextWrapping = 'Wrap'; $lines.Children.Add($t) | Out-Null }
  $more.Margin = '0,6,0,0'
  $basic.Text = "Rings: outer 5-hour, inner weekly`nBranch: {0}`nModel: {1}`nContext left: about {2}%`n~{3:N0} of {4:N0} tokens free" -f $s.Branch, $s.Model, $s.Left, [Math]::Max(0, $s.Window - $s.Used), $s.Window
  $basic.Text += "`n`nDoing: {0}{1}`nTool calls, last minute: {2}`nOutput, last 5 min: {3:N0} tokens/min`nFrom cache: {4}%`nSession age: {5} min" -f $labels[$s.State], $(if ($s.State -eq 'tool' -or $s.State -eq 'turbo') { if ($s.Tool) { " ($($s.Tool))" } }), $s.Calls, $s.Rate, $s.CachedShare, $s.Minutes
  if ($s.Errors) { $basic.Text += "`nTool errors in a row: $($s.Errors)" }
  if ($s.App) { $basic.Text = $s.Note }
  $name = if ($s.Low) { 'Running low' } else { $labels[$s.State] }
  $basic.Text = "$($s.Project)  |  $name`n" + $basic.Text
  $card.Child = $lines
  $popup = New-Object Windows.Controls.Primitives.Popup
  $popup.AllowsTransparency = $true; $popup.Placement = 'Top'; $popup.PlacementTarget = $panel
  $popup.IsHitTestVisible = $false; $popup.Child = $card

  # faded until hovered; an orb that needs you stays easier to see
  $rest = if ($s.State -eq 'wait') { 0.85 } else { $RestOpacity }
  $panel.Opacity = $rest
  $panel.Tag = @{ Rest = $rest; Id = $s.Id; Project = $s.Project; Mark = $mark; Glow = $glow; Session = $s; Orb = $grid; Source = $s.Source; Limits = $s.Limits; LimitsAt = $s.LimitsAt; Popup = $popup; More = $more }
  $panel.Add_MouseEnter({ Show-Details $this })
  $panel.Add_MouseLeave({ Hide-Details $this })

  # a press that moves the window is a drag, otherwise it is a click
  $panel.Add_MouseLeftButtonDown({
    $_.Handled = $true
    $this.Tag.Popup.IsOpen = $false
    $x = $window.Left; $y = $window.Top
    $window.DragMove()
    if ([Math]::Abs($window.Left - $x) -lt 4 -and [Math]::Abs($window.Top - $y) -lt 4) {
      $window.Left = $x; $window.Top = $y  # a click never nudges the row
      try { Open-Tool $this.Tag.Id $this.Tag.Source $this.Tag.Project } catch { }
    }
  })
  $panel
}

# The Wisp itself: a small flame that drifts above the orbs and offers tips.
function New-Wisp {
  $canvas = New-Object Windows.Controls.Canvas
  $canvas.Width = 256; $canvas.Height = 256
  $flame = New-Object Windows.Shapes.Path
  $flame.Data = [Windows.Media.Geometry]::Parse('M128,26 C150,70 200,96 200,150 C200,192 168,222 128,222 C88,222 56,192 56,150 C56,120 72,100 90,82 C92,104 100,116 112,120 C104,86 110,54 128,26 Z')
  $fill = New-Object Windows.Media.LinearGradientBrush
  $fill.StartPoint = '0,1'; $fill.EndPoint = '1,0'
  foreach ($stop in @(@('#35d0c0', 0), @('#8f7bff', 0.55), @('#ff7ad9', 1))) {
    $fill.GradientStops.Add((New-Object Windows.Media.GradientStop ([Windows.Media.ColorConverter]::ConvertFromString($stop[0])), $stop[1]))
  }
  $flame.Fill = $fill
  $canvas.Children.Add($flame) | Out-Null
  Set-Skin $flame $script:opt.Skin
  $eyes = New-Object Windows.Controls.Canvas
  foreach ($x in 97, 141) {
    $eye = New-Object Windows.Shapes.Ellipse
    $eye.Width = 18; $eye.Height = 30; $eye.Fill = Brush '#12142a'
    [Windows.Controls.Canvas]::SetLeft($eye, $x); [Windows.Controls.Canvas]::SetTop($eye, 145)
    $eyes.Children.Add($eye) | Out-Null
  }
  $canvas.Children.Add($eyes) | Out-Null
  Start-Blink $eyes 5

  $view = New-Object Windows.Controls.Viewbox
  $view.Width = $script:opt.Flame; $view.Height = $script:opt.Flame; $view.Child = $canvas; $view.Opacity = 0.6
  $view.Cursor = [Windows.Input.Cursors]::Help
  $view.RenderTransformOrigin = New-Object Windows.Point 0.5, 0.5
  $view.RenderTransform = New-Object Windows.Media.RotateTransform 0
  $glow = New-Object Windows.Media.Effects.DropShadowEffect
  $glow.ShadowDepth = 0; $glow.BlurRadius = 12; $glow.Color = [Windows.Media.ColorConverter]::ConvertFromString($colors.idle)
  $view.Effect = $glow

  $text = New-Object Windows.Controls.TextBlock
  $text.Foreground = Brush '#e8eaff'; $text.FontSize = 11; $text.TextWrapping = 'Wrap'
  $bubble = New-Object Windows.Controls.Border
  $bubble.CornerRadius = '16,16,3,16'; $bubble.BorderThickness = 1.5; $bubble.BorderBrush = $flame.Fill; $bubble.Background = Brush '#F212142A'; $bubble.Padding = '10,7,10,8'; $bubble.Width = 200
  $name = New-Object Windows.Controls.TextBlock
  $name.Text = 'Wisp says'; $name.FontSize = 10; $name.FontWeight = 'Bold'; $name.Margin = '0,0,0,2'; $name.Foreground = $flame.Fill
  $body = New-Object Windows.Controls.StackPanel
  $body.Children.Add($name) | Out-Null; $body.Children.Add($text) | Out-Null
  $bubble.Child = $body
  $popup = New-Object Windows.Controls.Primitives.Popup
  $popup.AllowsTransparency = $true; $popup.Placement = 'Top'; $popup.PlacementTarget = $view
  $popup.IsHitTestVisible = $false; $popup.Child = $bubble
  $view.Tag = @{ Popup = $popup; Text = $text; Glow = $glow; Bubble = $bubble; Name = $name }

  # click for another tip, double-click to reload
  $view.Add_MouseLeftButtonDown({ $_.Handled = $true; if ($_.ClickCount -ge 2) { Restart-Wisp; return }; $this.Tag.Text.Text = Get-Tip })
  $view
}

# It drifts all over the row. Your pointer only needs to come near to stop it, but
# an orb always wins: inside an orb's circle the flame is ignored.
$script:held = $false
function Test-OnOrb($p) {
  $slot = 84 * $Size
  for ($i = 0; $i -lt $stack.Children.Count; $i++) {
    $dx = $p.X - ($stack.Margin.Left + ($i + 0.5) * $slot); $dy = $p.Y - ($stack.Margin.Top + 56 * $Size)
    if ([Math]::Sqrt($dx * $dx + $dy * $dy) -le $(if ($stack.Children[$i].IsMouseOver) { 46 } else { 33 }) * $Size) { return $true }
  }
  $false
}
function Set-Held([bool]$on) {
  if ($on -eq $script:held) { return }
  $script:held = $on
  if ($on) { $script:hush.Stop(); $wisp.Opacity = 1; $wisp.Tag.Text.Text = Get-Tip; [void](Open-Popup $wisp.Tag.Popup $wisp) }
  else { $wisp.Opacity = 0.6; $wisp.Tag.Popup.IsOpen = $false }
}
# While your pointer is on an orb the flame has one job: glide to the top corner of
# that orb, on the side away from the pointer, and wait there.
$script:avoid = $null
$script:park = $null
function Step-Park([double]$dt, [double]$max) {
  $p = $script:avoid
  if (-not $p) { $script:park = $null; return $false }
  $slot = 84 * $Size
  $i = [Math]::Max(0.0, [Math]::Min($stack.Children.Count - 1, [int][Math]::Floor(($p.X - $stack.Margin.Left) / $slot)))
  if (-not $script:park -or $script:park.Orb -ne $i) {   # pick the side once per orb
    $centre = $stack.Margin.Left + ($i + 0.5) * $slot
    $side = if ($p.X -gt $centre) { -1 } else { 1 }
    $x = $centre + $side * $slot / 2 - $wisp.Width / 2
    if ($x -lt 0 -or $x -gt $max) { $x = $centre - $side * $slot / 2 - $wisp.Width / 2 }
    $script:park = @{ Orb = $i; X = [Math]::Max(0.0, [Math]::Min($max, $x)); Y = [Math]::Max(0.0, $stack.Margin.Top + 24 * $Size - $wisp.Height / 2) }
  }
  # ease in without overshoot
  $f = $script:fly
  $k = [Math]::Min(1.0, 6 * $dt); $limit = 160 * $dt
  $f.X += [Math]::Max(-$limit, [Math]::Min($limit, ($script:park.X - $f.X) * $k))
  $f.Y += [Math]::Max(-$limit, [Math]::Min($limit, ($script:park.Y - $f.Y) * $k))
  # wander from here once you move away
  $f.TX = $f.X; $f.TY = $f.Y; $f.VX = 0; $f.VY = 0; $f.Next = 0.4
  [Windows.Controls.Canvas]::SetLeft($wisp, $f.X); [Windows.Controls.Canvas]::SetTop($wisp, $f.Y)
  $wisp.RenderTransform.Angle = 0
  $true
}
function Watch-Pointer {
  if (-not $window.IsVisible) { return }
  $c = [Windows.Forms.Cursor]::Position
  $p = $root.PointFromScreen((New-Object Windows.Point $c.X, $c.Y))
  $onOrb = Test-OnOrb $p
  $script:avoid = if ($onOrb) { $p } else { $null }
  $wisp.IsHitTestVisible = -not $onOrb
  $dx = $p.X - ([Windows.Controls.Canvas]::GetLeft($wisp) + $wisp.Width / 2)
  $dy = $p.Y - ([Windows.Controls.Canvas]::GetTop($wisp) + $wisp.Height / 2)
  # a wider reach to catch it than to keep hold of it would flicker, so the reverse
  $reach = $wisp.Width / 2 + $(if ($script:held) { 30 } else { 22 })
  Set-Held (-not $onOrb -and [Math]::Sqrt($dx * $dx + $dy * $dy) -le $reach)
}
$script:fly = @{ X = 0.0; Y = 12.0; VX = 0.0; VY = 0.0; TX = 0.0; TY = 12.0; Next = 0.0; Time = 0.0 }
$script:clock = [Diagnostics.Stopwatch]::StartNew()
function Step-Wisp {
  $dt = [Math]::Min(0.1, $script:clock.Elapsed.TotalSeconds); $script:clock.Restart()
  Watch-Pointer
  if ($script:quiet -or $script:held) { return }
  $orbs = $stack.Children
  if (-not $orbs.Count) { return }
  $max = [double][Math]::Max(1.0, $root.ActualWidth - $wisp.Width)
  $slot = 84 * $Size
  if (Step-Park $dt $max) {
    Step-Energy $dt ($script:fly.X + $wisp.Width / 2) ($script:fly.Y + $wisp.Height / 2)
    Step-Dwell
    return
  }
  # stay beside an open message so its bubble is not left behind
  if ($wisp.Tag.Popup.IsOpen) { return }
  # It drifts toward a random spot like something on a soft spring, and picks the
  # next one before it settles, so the path curves and never stops.
  $f = $script:fly
  $f.Time += $dt; $f.Next -= $dt
  $low = [Math]::Max(1.0, $stack.Margin.Top + 90 * $Size - $wisp.Height)
  if ($f.Next -le 0 -or ([Math]::Abs($f.TX - $f.X) + [Math]::Abs($f.TY - $f.Y)) -lt 18) {
    # somewhere within a few orbs, so it wanders and does not dash across the row
    $f.TX = [Math]::Max(0.0, [Math]::Min($max, $f.X + (Get-Random -Minimum -2.6 -Maximum 2.6) * $slot))
    if ($f.X -lt $slot) { $f.TX = [Math]::Min($max, $f.X + (Get-Random -Minimum 0.8 -Maximum 2.6) * $slot) }
    if ($f.X -gt $max - $slot) { $f.TX = [Math]::Max(0.0, $f.X - (Get-Random -Minimum 0.8 -Maximum 2.6) * $slot) }
    $f.TY = Get-Random -Minimum 0.0 -Maximum ([double][Math]::Max(1.0, $low))
    $f.Next = Get-Random -Minimum 1.5 -Maximum 4.0
  }
  $f.VX += (($f.TX - $f.X) * 0.9 - $f.VX * 1.5) * $dt
  $f.VY += (($f.TY - $f.Y) * 1.6 - $f.VY * 1.8) * $dt
  $speed = [Math]::Sqrt($f.VX * $f.VX + $f.VY * $f.VY)
  if ($speed -gt 55) { $f.VX *= 55 / $speed; $f.VY *= 55 / $speed }
  $f.X = [Math]::Max(0.0, [Math]::Min($max, $f.X + $f.VX * $dt))
  $f.Y += $f.VY * $dt
  # a gentle flutter on top of the drift
  $x = $f.X
  $y = [Math]::Max(0.0, $f.Y + 2.5 * [Math]::Sin($f.Time * 3.1) + 1.5 * [Math]::Sin($f.Time * 1.3))
  $centre = $x + $wisp.Width / 2
  [Windows.Controls.Canvas]::SetLeft($wisp, $x); [Windows.Controls.Canvas]::SetTop($wisp, $y)
  $wisp.RenderTransform.Angle = [Math]::Max(-14.0, [Math]::Min(14.0, $f.VX * 0.35))

  Step-Energy $dt ($x + $wisp.Width / 2) ($y + $wisp.Height / 2)
}

# The Wisp feeds the orbs it passes. A fed orb shines up to your chosen visibility and
# never past it; one left alone for a while grows weak. Alerts are never dimmed.
$script:energy = @{}
function Step-Energy([double]$dt, [double]$cx, [double]$cy) {
  $slot = 84 * $Size
  $sessions = @($script:sessions)
  for ($i = 0; $i -lt $stack.Children.Count -and $i -lt $sessions.Count; $i++) {
    $orb = $stack.Children[$i]
    $id = $orb.Tag.Id
    $e = if ($script:energy.ContainsKey($id)) { $script:energy[$id] } else { 1.0 }
    $dx = ($stack.Margin.Left + ($i + 0.5) * $slot) - $cx
    $dy = ($stack.Margin.Top + 56 * $Size) - $cy
    $d = [Math]::Sqrt($dx * $dx + $dy * $dy)
    $near = [Math]::Max(0.0, 1.0 - $d / $slot)
    # about a second of company refills it; thirty seconds alone drains it
    $e = if ($orb.IsMouseOver) { 1.0 } elseif ($near -gt 0.2) { [Math]::Min(1.0, $e + 1.6 * $near * $dt) } else { [Math]::Max(0.0, $e - $dt / 30) }
    $script:energy[$id] = $e
    $look = if ($orb.IsMouseOver) { 0.0 } else { 3.5 * $near / [Math]::Max(1.0, $d) }
    $orb.Tag.Mark.RenderTransform.X = -$dx * $look; $orb.Tag.Mark.RenderTransform.Y = -$dy * $look
    if ($orb.IsMouseOver) { continue }
    $rest = $orb.Tag.Rest
    $alert = $sessions[$i].State -eq 'wait' -or $sessions[$i].Low
    $orb.Opacity = if ($alert) { $rest } else { $rest * (0.4 + 0.6 * $e) }
    $blur = [Math]::Round(2 + 20 * $e)
    if ($orb.Tag.Glow.BlurRadius -ne $blur) { $orb.Tag.Glow.BlurRadius = $blur }
    if ($near -gt 0.5) { $wisp.Tag.Glow.Color = [Windows.Media.ColorConverter]::ConvertFromString($colors[$sessions[$i].State]) }
  }
}

# A short message that closes by itself. Used only when something changes.
function Say-Wisp([string]$message, [int]$seconds = 5) {
  if ($script:quiet -or $script:held -or $stack.IsMouseOver -or -not $window.IsVisible) { return }
  $wisp.Tag.Text.Text = $message
  $wisp.Opacity = 1
  [void](Open-Popup $wisp.Tag.Popup $wisp)
  $script:hush.Stop(); $script:hush.Interval = [TimeSpan]::FromSeconds($seconds); $script:hush.Start()
}
$script:hush = New-Object Windows.Threading.DispatcherTimer
$script:hush.Add_Tick({
  $script:hush.Stop()
  if (-not $script:held) { $wisp.Tag.Popup.IsOpen = $false; $wisp.Opacity = 0.6 }
})

$script:recent = @()
function Get-Tip {
  $urgent = @(); $report = @()
  foreach ($s in @($script:sessions)) {
    $p = $s.Project
    if ($s.State -eq 'wait') { $urgent += "$p is waiting for you. Click its orb to jump there." }
    if ($s.State -eq 'stuck') { $urgent += "$p keeps hitting errors. A short hint from you may save tokens." }
    if ($s.Left -lt 25) { $urgent += "$p has about $($s.Left)% context left. Try /compact, or start fresh." }
    if ($s.Minutes -ge 90) { $report += "$p has been open $([int]($s.Minutes / 60))h $($s.Minutes % 60)m. Stretch your legs?" }
    if ($s.Rate -gt 0) { $report += "$p is writing about $('{0:N0}' -f $s.Rate) tokens a minute." }
    if ($s.CachedShare -ge 60) { $report += "$p reuses $($s.CachedShare)% from cache. Staying on one task helps that." }
    foreach ($line in (Get-ForecastText $(if ($s.Source -eq 'codex') { $s.Limits } elseif ($s.Source -eq 'claude') { Get-Limits }))) { $urgent += $line }
    $r = Get-Rings $s
    foreach ($w in @(@('5-hour', $r.Five, $r.Bars[0]), @('weekly', $r.Week, $r.Bars[1]))) {
      if ($null -eq $w[1] -or $w[2] -lt 0) { continue }
      if ($w[1] -lt 25) { $urgent += "Only $([int]$w[1])% of the $($w[0]) limit is left. Save big tasks for after the reset." }
      elseif ($w[1] -ge $w[2]) { $report += "You're on pace: $([int]$w[1])% of the $($w[0]) limit left, $($w[2])% of the time to go." }
      else { $report += "Using the $($w[0]) limit a bit fast: $([int]$w[1])% left with $($w[2])% of the time to go." }
    }
  }
  $report += Get-Recap
  $hour = (Get-Date).Hour
  $general = @(
    $(if ($hour -lt 5) { "Late one. The bug will still be there tomorrow." } elseif ($hour -lt 12) { "Morning. Pick the hardest task while you're fresh." } elseif ($hour -lt 18) { "Afternoon check: have you had some water?" } else { "Evening. Commit before you call it a day." }),
    'Outer ring: 5-hour limit. Inner ring: weekly limit.',
    'A gold dot shows time left until reset. Ring past the dot means you should last.',
    'Click an orb to jump to its tool.',
    'Drag any orb to move the row. Right-click for settings.',
    'Something looks stuck? Double-click me to reload.',
    'New task? A fresh session uses fewer tokens than a long one.',
    'Name the files you mean. It saves the model from searching.',
    'Say what done looks like. Fewer retries, fewer tokens.',
    'Ask for a plan first on big changes.',
    'Commit often, so a wrong turn is cheap to undo.',
    'Paste the exact error, not a description of it.',
    'Small model for chores, big model for hard problems.',
    'Never paste passwords or API keys into a chat.',
    'Read the diff before you accept it.',
    'I am a little flame. I mostly float.'
  )
  # urgent first, then this session's numbers or a tip, never one of the last few shown
  $fresh = @($urgent | Select-Object -Unique | Where-Object { $script:recent -notcontains $_ })
  if (-not $fresh.Count) {
    $pool = if ((Get-Random -Maximum 2) -and $report.Count) { $report } else { $general }
    $fresh = @($pool | Where-Object { $script:recent -notcontains $_ })
    if (-not $fresh.Count) { $fresh = @($general | Where-Object { $script:recent -notcontains $_ }) }
    $pick = $fresh | Get-Random
  } else { $pick = $fresh[0] }
  $script:recent = @(@($pick) + $script:recent | Select-Object -First 8)
  $pick
}

$window = New-Object Windows.Window
$window.WindowStyle = 'None'; $window.AllowsTransparency = $true; $window.Background = 'Transparent'
$window.Topmost = $true; $window.ShowInTaskbar = $false; $window.SizeToContent = 'WidthAndHeight'
$window.ShowActivated = $false; $window.Title = 'Wisp'
$icon = Join-Path $PSScriptRoot 'wisp.ico'
if (Test-Path $icon) { $window.Icon = [Windows.Media.Imaging.BitmapFrame]::Create([Uri]$icon) }
$stack = New-Object Windows.Controls.StackPanel
$stack.Orientation = 'Horizontal'
$stack.MinWidth = 60; $stack.MinHeight = 56  # room for the flame alone
$stack.LayoutTransform = New-Object Windows.Media.ScaleTransform $Size, $Size
$stack.Margin = '22,8,22,0'  # a little room past both ends for the flame
$root = New-Object Windows.Controls.Grid
$layer = New-Object Windows.Controls.Canvas   # no background: only the flame catches the mouse
$root.Children.Add($stack) | Out-Null; $root.Children.Add($layer) | Out-Null
$wisp = New-Wisp
[Windows.Controls.Canvas]::SetLeft($wisp, 0); [Windows.Controls.Canvas]::SetTop($wisp, 0)
$layer.Children.Add($wisp) | Out-Null
Set-FlameSize $script:opt.Flame
$window.Content = $root
# keep the bottom right corner still, so the row grows up and left and stays on screen
$window.Add_SizeChanged({
  if ($_.PreviousSize.Width -gt 0) {
    if ($script:opt.Corner -like '*Right') { $window.Left -= $_.NewSize.Width - $_.PreviousSize.Width }
    if ($script:opt.Corner -like 'Bottom*') { $window.Top -= $_.NewSize.Height - $_.PreviousSize.Height }
  }
})

$menu = New-Object Windows.Controls.ContextMenu
Initialize-Menu $menu
$window.ContextMenu = $menu
$window.Add_MouseLeftButtonDown({ $window.DragMove() })

$script:previous = @{}
$script:signature = $null
function Update-Orbs {
  if ($stack.IsMouseOver) { return }  # do not rebuild under the pointer
  $sessions = @(Get-Sessions)
  $sig = ($sessions | ForEach-Object { "$($_.Id):$($_.State):$($_.Left):$($_.Project):$($_.Low):$($_.Soon):$($r = Get-Rings $_; "$($r.Five),$($r.Week),$($r.Bars -join ',')")" }) -join ';'
  if ($sig -eq $script:signature) { return }
  $script:signature = $sig
  $stack.Children.Clear()
  $now = @{}
  foreach ($s in $sessions) {
    if (-not $script:away) { $stack.Children.Add((New-Orb $s)) | Out-Null }
    if ($s.State -eq 'wait' -and $script:previous[$s.Id] -ne 'wait' -and $script:opt.Sound -and -not $script:away) { [Media.SystemSounds]::Asterisk.Play() }
    $was = $script:previous[$s.Id]
    if ($was -and $was -ne $s.State) {
      if ($s.State -eq 'wait') { Say-Wisp "$($s.Project) needs you." 6 }
      elseif ($s.State -eq 'done' -and $was -in 'think', 'tool', 'turbo') { Say-Wisp "$($s.Project) is done." 4 }
    }
    $now[$s.Id] = $s.State
  }
  $script:previous = $now
  $script:sessions = $sessions
  Update-Tray
  $mood = if (@($sessions | Where-Object { $_.State -eq 'wait' }).Count) { 'wait' }
          elseif (@($sessions | Where-Object { $_.State -in 'think', 'tool', 'turbo' }).Count) { 'think' } else { 'idle' }
  $wisp.Tag.Glow.Color = [Windows.Media.ColorConverter]::ConvertFromString($colors[$mood])
}

if ($Snapshot) {
  Update-Orbs
  if ($Expand) {
    $stack.Measure((New-Object Windows.Size 2000, 2000)); "before hover: $($stack.DesiredSize)"
    $p = $stack.Children[0]; Show-Details $p
    $stack.InvalidateMeasure(); $stack.Measure((New-Object Windows.Size 2000, 2000)); "during hover: $($stack.DesiredSize)"
    Hide-Details $p
  }
  $stack.Measure((New-Object Windows.Size 4000, 2000))
  $root.Measure((New-Object Windows.Size 4000, 2000)); $root.Arrange((New-Object Windows.Rect $root.DesiredSize))
  [Windows.Controls.Canvas]::SetLeft($wisp, $root.ActualWidth - $wisp.Width - 4)
  $root.UpdateLayout()
  $bmp = New-Object Windows.Media.Imaging.RenderTargetBitmap ([int]$root.ActualWidth), ([int]$root.ActualHeight), 96, 96, ([Windows.Media.PixelFormats]::Pbgra32)
  $bmp.Render($root)
  $enc = New-Object Windows.Media.Imaging.PngBitmapEncoder
  $enc.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bmp))
  $out = [IO.File]::Create($Snapshot); $enc.Save($out); $out.Dispose()
  return
}

$area = [Windows.SystemParameters]::WorkArea
$window.Left = $area.Right - 280; $window.Top = $area.Bottom - 120
$window.Add_ContentRendered({ Move-ToCorner })

$timer = New-Object Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromSeconds(2)
$timer.Add_Tick({ Step-Timer })
$timer.Start()
$flight = New-Object Windows.Threading.DispatcherTimer ([Windows.Threading.DispatcherPriority]::Render)
$flight.Interval = [TimeSpan]::FromMilliseconds(15)
$flight.Add_Tick({ try { Step-Wisp } catch { } })
$window.Add_IsVisibleChanged({ if ($window.IsVisible) { $script:clock.Restart(); $flight.Start() } else { $flight.Stop() } })
$window.Add_Closed({ Stop-Wisp })
Start-Tray
$script:away = [bool]$Hidden
Sync-Watch
try { Clear-OldState } catch { }
try { Update-Orbs } catch { }   # the timer tries again
if (@($script:sessions).Count -and -not $script:away) { $window.Show() }
[Windows.Threading.Dispatcher]::Run()

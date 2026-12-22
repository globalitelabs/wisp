# Wisp extras: settings, tray icon, change watching, skins, forecast, alerts, recap, breaks, full-screen hide,
# exact-tab jump and Gemini CLI sessions. Dot-sourced by wisp.ps1.

$script:dataDir = Split-Path $StateDir -Parent
$script:settingsFile = Join-Path $script:dataDir 'settings.json'
$script:todayFile = Join-Path $script:dataDir 'today.json'
$script:readOnly = [bool]($Demo -or $Snapshot)
# by its full path, asked from Windows itself, never by name
$script:shell = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'

# At start: removes what Wisp's own hook and status line wrote for sessions untouched for
# 30 days. Only files with a session id as name and exactly their content, only in Wisp's folder.
function Clear-OldState {
  $own = Join-Path $env:LOCALAPPDATA 'Wisp\state'
  if ($script:readOnly -or $StateDir -ne $own -or -not (Test-Path -LiteralPath $own)) { return }
  foreach ($d in $own, (Split-Path $own)) { if ((Get-Item -LiteralPath $d -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { return } }
  $old = [DateTime]::UtcNow.AddDays(-30)
  foreach ($f in Get-ChildItem -LiteralPath $own -File) {
    if ($f.LastWriteTimeUtc -ge $old -or $f.Length -gt 100 -or $f.Name -notmatch '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\.(json|win|ctx)$') { continue }
    $want = if ($f.Extension -eq '.json') { '^\s*\{"state":"[a-z]+"\}\s*$' } else { '^\s*\d+\s*$' }
    try { if ([IO.File]::ReadAllText($f.FullName) -match $want) { Remove-Item -LiteralPath $f.FullName } } catch { }
  }
}

$skins = [ordered]@{
  Aurora = '#35d0c0', '#8f7bff', '#ff7ad9'
  Ember  = '#ff4d5e', '#ff8a3d', '#ffd76a'
  Mint   = '#0f9d7a', '#35d0c0', '#c8fff6'
  Frost  = '#5a7cff', '#7fd4ff', '#f2f3ff'
}

# ---- settings, remembered between runs ----
$script:opt = @{ Size = $Size; Rest = $RestOpacity; Sound = $true; Quiet = $false; Skin = 'Aurora'; Flame = 30
                 AllowClaude = $null; AllowCodex = $null; AllowGemini = $null; AllowGeminiApp = $null; Permit = $null
                 Corner = 'BottomRight'; HideFullScreen = $true; Breaks = $true; AutoStart = $true }
if (-not $script:readOnly -and (Test-Path $script:settingsFile)) {
  try {
    $saved = Get-Content $script:settingsFile -Raw | ConvertFrom-Json
    foreach ($k in @($script:opt.Keys)) { if ($null -ne $saved.$k) { $script:opt[$k] = $saved.$k } }
  } catch { }
}
foreach ($k in 'Size', 'Rest', 'Flame') {   # a damaged file must not stop Wisp
  $default = @{ Size = $Size; Rest = $RestOpacity; Flame = 30 }[$k]
  try { $script:opt[$k] = [double]$script:opt[$k]; if ($script:opt[$k] -le 0) { $script:opt[$k] = $default } } catch { $script:opt[$k] = $default }
}
$script:Size = [double]$script:opt.Size
$script:RestOpacity = [double]$script:opt.Rest
$script:quiet = [bool]$script:opt.Quiet

# ---- permission: nothing is read until you allow it ----
# One answer (Permit) covers every tool, also ones that turn up later. A tool switched on
# or off by itself under Connected tools (Allow...) keeps its own answer.
$script:tools = [ordered]@{
  Claude    = @{ Name = 'Claude Code'; Folder = '.claude'; Apps = @('claude') }
  Codex     = @{ Name = 'Codex and ChatGPT app'; Folder = '.codex'; Apps = @('codex', 'ChatGPT', 'ChatGPT Classic') }
  Gemini    = @{ Name = 'Gemini CLI'; Folder = '.gemini'; Apps = @() }
  GeminiApp = @{ Name = 'Gemini app (open or not)' }
}
$script:asking = $null
$script:skipped = $false
$script:toolItems = @{}

function Test-Allowed([string]$key) {
  if ($Demo) { return $true }
  $own = $script:opt["Allow$key"]
  if ($null -ne $own) { $own -eq $true } else { $script:opt.Permit -eq $true }
}

# Installed or open right now? Looks only for its folder and its program, never inside.
function Test-Present([string]$key) {
  if ($key -eq 'GeminiApp') { return [bool](Get-GeminiApp) }
  $tool = $script:tools[$key]
  if (Test-Path (Join-Path $env:USERPROFILE $tool.Folder)) { return $true }
  foreach ($app in $tool.Apps) { if ([Diagnostics.Process]::GetProcessesByName($app).Count) { return $true } }
  $false
}

# Asks once, when a tool without an answer is first there.
function Request-Access {
  if ($script:readOnly -or $script:asking -or $script:skipped -or $null -ne $script:opt.Permit) { return }
  foreach ($key in $script:tools.Keys) {
    if ($null -eq $script:opt["Allow$key"] -and (Test-Present $key)) { Show-Consent; return }
  }
}

# A small question window. Each choice is a label and the value its button carries.
function New-Box([string]$title, $texts, $choices, [scriptblock]$onPick) {
  $box = New-Object Windows.Window
  $box.WindowStyle = 'None'; $box.AllowsTransparency = $true; $box.Background = 'Transparent'
  $box.Topmost = $true; $box.ShowInTaskbar = $false; $box.ShowActivated = $false
  $box.SizeToContent = 'WidthAndHeight'; $box.Title = $title
  $frame = New-Object Windows.Controls.Border
  $frame.CornerRadius = 14; $frame.Background = Brush '#F712142A'; $frame.BorderBrush = Brush '#8f7bff'; $frame.BorderThickness = 1.5; $frame.Padding = '14,12,14,12'; $frame.Width = 280
  $stackBox = New-Object Windows.Controls.StackPanel
  foreach ($pair in @(@($texts[0], 13, 'Bold'), @($texts[1], 11, 'Normal'), @($texts[2], 10, 'Normal'))) {
    $t = New-Object Windows.Controls.TextBlock
    $t.Text = $pair[0]; $t.FontSize = $pair[1]; $t.FontWeight = $pair[2]; $t.TextWrapping = 'Wrap'; $t.Foreground = Brush '#e8eaff'; $t.Margin = '0,0,0,8'
    $stackBox.Children.Add($t) | Out-Null
  }
  $row = New-Object Windows.Controls.StackPanel
  $row.Orientation = 'Horizontal'; $row.HorizontalAlignment = 'Right'
  foreach ($label in $choices.Keys) {
    $b = New-Object Windows.Controls.Button
    $b.Content = $label; $b.Padding = '12,3,12,3'; $b.Margin = '8,0,0,0'; $b.Tag = $choices[$label]
    $b.IsCancel = ($label -eq 'Cancel')
    $b.Add_Click($onPick)
    $row.Children.Add($b) | Out-Null
  }
  $stackBox.Children.Add($row) | Out-Null
  $frame.Child = $stackBox; $box.Content = $frame
  $box.Add_ContentRendered({
    $area = [Windows.SystemParameters]::WorkArea
    $this.Left = $area.Right - $this.ActualWidth - 16; $this.Top = $area.Bottom - $this.ActualHeight - 130
  })
  $box
}

function Show-Consent {
  $kept = @($script:tools.Keys | Where-Object { $null -ne $script:opt["Allow$_"] }).Count
  $texts = 'Let Wisp follow your AI tools?',
    "One answer for Claude Code, Codex, the ChatGPT app, Gemini CLI and the Gemini app, now or installed later.`n`nWisp reads session files and the ChatGPT app's thread records on this PC to find status and usage numbers. For the Gemini app it only checks whether it is open. It never keeps, shows or sends your prompts or replies.",
    "$(if ($kept) { 'Tools you already switched on or off stay that way. ' })Change this any time: right-click Wisp, Connected tools."
  $script:asking = New-Box 'Wisp permission' $texts ([ordered]@{ 'Not now' = $false; Allow = $true }) {
    $yes = [bool]$this.Tag
    $script:asking.Close()
    Set-Option 'Permit' $yes
  }
  # closed without an answer: nothing is read, and it asks again only after a restart
  $script:asking.Add_Closed({ $script:skipped = $true; $script:asking = $null })
  $script:asking.Show()
}

# Quit in Wisp's own menu asks first. Quit on the notification area icon does not.
$script:leave = $null
function Show-Quit {
  if ($script:leave) { [void]$script:leave.Activate(); return }
  $texts = 'Quit Wisp, or just hide it?', 'Hidden, Wisp keeps running with only its icon in the hidden icons (^) by the clock. Click that icon to bring it back.', 'Quit on that icon closes Wisp without asking.'
  $script:leave = New-Box 'Quit Wisp' $texts ([ordered]@{ Cancel = 'cancel'; Hide = 'hide'; Quit = 'quit' }) {
    $pick = $this.Tag
    $script:leave.Close()
    if ($pick -eq 'hide') { Set-Away $true } elseif ($pick -eq 'quit') { Stop-Wisp }
  }
  $script:leave.ShowActivated = $true
  $script:leave.Add_Closed({ $script:leave = $null })
  $script:leave.Show()
}

function Save-Json($path, $value) {
  if ($script:readOnly) { return }
  New-Item -ItemType Directory -Force $script:dataDir | Out-Null
  [IO.File]::WriteAllText($path, ($value | ConvertTo-Json))
}

function Set-Skin($flame, [string]$name) {
  if (-not $skins.Contains($name)) { $name = 'Aurora' }
  $fill = New-Object Windows.Media.LinearGradientBrush
  $fill.StartPoint = '0,1'; $fill.EndPoint = '1,0'
  $at = 0, 0.55, 1
  for ($i = 0; $i -lt 3; $i++) {
    $fill.GradientStops.Add((New-Object Windows.Media.GradientStop ([Windows.Media.ColorConverter]::ConvertFromString($skins[$name][$i])), $at[$i]))
  }
  $flame.Fill = $fill
}

function Set-FlameSize([double]$px) {
  $wisp.BeginAnimation([Windows.FrameworkElement]::HeightProperty, $null)
  $wisp.Width = $px; $wisp.Height = $px
  # headroom so a big flame is not clipped at the top
  $stack.Margin = New-Object Windows.Thickness 22, ([Math]::Max(8, $px - 14)), 22, 0
}

function Move-ToCorner {
  $area = [Windows.SystemParameters]::WorkArea
  $window.Left = if ($script:opt.Corner -like '*Left') { $area.Left + 12 } else { $area.Right - $window.ActualWidth - 12 }
  $window.Top = if ($script:opt.Corner -like 'Top*') { $area.Top + 12 } else { $area.Bottom - $window.ActualHeight - 12 }
}

function Set-Option([string]$name, $value) {
  $script:opt[$name] = $value
  Save-Json $script:settingsFile $script:opt
  switch ($name) {
    'Size'   { $script:Size = [double]$value; $stack.LayoutTransform = New-Object Windows.Media.ScaleTransform $value, $value }
    'Rest'   { $script:RestOpacity = [double]$value }
    'Quiet'  { $script:quiet = [bool]$value; if ($value) { $wisp.Tag.Popup.IsOpen = $false; $script:energy = @{}; $script:signature = $null; Update-Orbs } }
    'Flame'  { Set-FlameSize $value }
    'Skin'   { $f = $wisp.Child.Children[0]; Set-Skin $f $value; $wisp.Tag.Bubble.BorderBrush = $f.Fill; $wisp.Tag.Name.Foreground = $f.Fill }
    'Corner' { Move-ToCorner }
  }
  if ($name -eq 'Permit' -or $name -like 'Allow*') { Sync-Watch }
  if ($name -in 'Size', 'Rest', 'Permit' -or $name -like 'Allow*') { $script:signature = $null; Update-Orbs }
}

# One submenu with a tick on the current choice.
function Add-Choice($parent, [string]$title, [string]$name, $choices) {
  $top = New-Object Windows.Controls.MenuItem
  $top.Header = $title
  foreach ($label in $choices.Keys) {
    $item = New-Object Windows.Controls.MenuItem
    $item.Header = $label
    $item.Tag = @($name, $choices[$label])
    $item.IsChecked = ("$($script:opt[$name])" -eq "$($choices[$label])")
    $item.Add_Click({
      foreach ($other in $this.Parent.Items) { $other.IsChecked = $false }
      $this.IsChecked = $true
      Set-Option $this.Tag[0] $this.Tag[1]
    })
    $top.Items.Add($item) | Out-Null
  }
  $parent.Items.Add($top) | Out-Null
}

function Add-Toggle($parent, [string]$title, [string]$name) {
  $item = New-Object Windows.Controls.MenuItem
  $item.Header = $title; $item.IsCheckable = $true; $item.Tag = $name
  $item.IsChecked = [bool]$script:opt[$name]
  $item.Add_Click({ Set-Option $this.Tag ([bool]$this.IsChecked) })
  $parent.Items.Add($item) | Out-Null
}

function Initialize-Menu($menu) {
  $recap = New-Object Windows.Controls.MenuItem
  $recap.Header = "Today's recap"
  $recap.Add_Click({ Show-Message (Get-Recap) 10 })
  $menu.Items.Add($recap) | Out-Null
  Add-Choice $menu 'Size' 'Size' ([ordered]@{ Small = 0.6; Medium = 0.75; Large = 1.0 })
  Add-Choice $menu 'Position' 'Corner' ([ordered]@{ 'Bottom right' = 'BottomRight'; 'Bottom left' = 'BottomLeft'; 'Top right' = 'TopRight'; 'Top left' = 'TopLeft' })
  Add-Choice $menu 'Faded visibility' 'Rest' ([ordered]@{ Faint = 0.15; Normal = 0.3; Clear = 0.6; Solid = 1.0 })
  $names = [ordered]@{}; foreach ($k in $skins.Keys) { $names[$k] = $k }
  Add-Choice $menu 'Wisp size' 'Flame' ([ordered]@{ Small = 20; Medium = 30; Big = 42; Huge = 56 })
  Add-Choice $menu 'Flame colour' 'Skin' $names
  $connected = New-Object Windows.Controls.MenuItem
  $connected.Header = 'Connected tools'
  $every = New-Object Windows.Controls.MenuItem
  $every.Header = 'Allow all'
  $every.Add_Click({
    foreach ($key in $script:tools.Keys) { $script:opt["Allow$key"] = $null }
    if ($script:asking) { $script:asking.Close() }
    Set-Option 'Permit' $true
  })
  $connected.Items.Add($every) | Out-Null
  foreach ($key in $script:tools.Keys) {
    Add-Toggle $connected $script:tools[$key].Name "Allow$key"
    $script:toolItems[$key] = $connected.Items[$connected.Items.Count - 1]
  }
  $connected.Add_SubmenuOpened({ foreach ($key in $script:tools.Keys) { $script:toolItems[$key].IsChecked = Test-Allowed $key } })
  $menu.Items.Add($connected) | Out-Null
  Add-Toggle $menu 'Sounds' 'Sound'
  Add-Toggle $menu 'Hide during full screen' 'HideFullScreen'
  Add-Toggle $menu 'Break reminders' 'Breaks'
  Add-Toggle $menu 'Quiet Wisp (no flying or messages)' 'Quiet'
  $boot = New-Object Windows.Controls.MenuItem
  $boot.Header = 'Start with Windows'; $boot.IsCheckable = $true
  $boot.Add_Click({ Set-AutoStart ([bool]$this.IsChecked) })
  $menu.Items.Add($boot) | Out-Null
  $menu.Tag = $boot
  $menu.Add_Opened({ $this.Tag.IsChecked = Test-AutoStart })   # it can also change in Task Manager
  $reload = New-Object Windows.Controls.MenuItem
  $reload.Header = 'Reload Wisp'; $reload.Add_Click({ Restart-Wisp })
  $menu.Items.Add($reload) | Out-Null
  $quit = New-Object Windows.Controls.MenuItem
  $quit.Header = 'Quit Wisp...'; $quit.Add_Click({ Show-Quit })
  $menu.Items.Add($quit) | Out-Null
}

# Starts a fresh copy and closes this one. Settings, permissions and today's recap are
# saved on disk first, and the tools' own logs are never touched.
$script:restarting = $false
function Restart-Wisp {
  if ($script:restarting -or $script:leaving) { return }
  $script:restarting = $true
  Save-Json $script:settingsFile $script:opt
  Save-Json $script:todayFile $script:day
  $file = Join-Path $PSScriptRoot 'wisp.ps1'
  $run = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$file`"", '-Reload')   # it waits until this copy is gone
  if ($script:away) { $run += '-Hidden' }   # hidden stays hidden
  if ($Demo) { $run += '-Demo' }
  try { Start-Process $script:shell -WindowStyle Hidden -WorkingDirectory $env:USERPROFILE -ArgumentList $run }
  catch { $script:restarting = $false; return }   # could not start: keep this one
  Stop-Wisp
}

# The one way out: saves today's recap and takes the icon away.
$script:leaving = $false
function Stop-Wisp {
  if ($script:leaving) { return }
  $script:leaving = $true
  $timer.Stop(); $flight.Stop()
  Save-Json $script:todayFile $script:day
  Remove-Tray
  # all is saved: should Windows hold the process up, it ends itself after 5 seconds
  if ([Environment]::CommandLine -like '*-File*wisp.ps1*') { [Wisp.Watcher]::EndWithin(5000) }
  $script:watch.Dispose()
  foreach ($box in $script:asking, $script:leave) { if ($box) { $box.Close() } }
  try { $window.Close() } catch { }   # already closing when it began there
  Exit-Single   # last: only now may another copy take over
  [Windows.Threading.Dispatcher]::CurrentDispatcher.InvokeShutdown()
}

# ---- start with Windows: a shortcut in your own Startup folder, no admin rights ----
# The installer adds it. Turned off here, it stays off, also after a reinstall.
$script:startLink = Join-Path ([Environment]::GetFolderPath('Startup', 'DoNotVerify')) 'Wisp.lnk'
$script:startFlags = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder'

# Task Manager can switch the shortcut off without removing it: an odd first byte.
function Test-AutoStart {
  if (-not (Test-Path $script:startLink)) { return $false }
  $flag = (Get-ItemProperty $script:startFlags -ErrorAction SilentlyContinue).(Split-Path $script:startLink -Leaf)
  -not ($flag -and ($flag[0] -band 1))
}

function Set-AutoStart([bool]$on) {
  if ($script:readOnly) { return }
  if ($on) {
    New-Item -ItemType Directory -Force (Split-Path $script:startLink) | Out-Null
    $link = (New-Object -ComObject WScript.Shell).CreateShortcut($script:startLink)
    $link.TargetPath = $script:shell; $link.WindowStyle = 7; $link.WorkingDirectory = $env:USERPROFILE
    $link.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$(Join-Path $PSScriptRoot 'wisp.ps1')`""
    $link.IconLocation = Join-Path $PSScriptRoot 'wisp.ico'; $link.Save()
    if (-not (Test-AutoStart)) { Remove-ItemProperty $script:startFlags (Split-Path $script:startLink -Leaf) -ErrorAction SilentlyContinue }
  } else { Remove-Item $script:startLink -ErrorAction SilentlyContinue }
  Set-Option 'AutoStart' $on
}

# ---- notification area icon, hide and show ----
$script:tray = $null
$script:away = $false    # hidden by you, until you bring it back
$script:peek = [DateTime]::MinValue
function Start-Tray {
  $script:tray = New-Object Windows.Forms.NotifyIcon
  $script:tray.Icon = New-Object Drawing.Icon (Join-Path $PSScriptRoot 'wisp.ico'), ([Windows.Forms.SystemInformation]::SmallIconSize)
  $items = New-Object Windows.Forms.ContextMenu
  $script:trayToggle = $items.MenuItems.Add('Hide Wisp', [EventHandler]{ Set-Away (-not $script:away) })
  $script:trayToggle.DefaultItem = $true
  [void]$items.MenuItems.Add('Reload Wisp', [EventHandler]{ Restart-Wisp })
  [void]$items.MenuItems.Add('Quit Wisp', [EventHandler]{ Stop-Wisp })
  $script:tray.ContextMenu = $items
  $script:tray.Add_MouseClick({ if ($_.Button -eq 'Left') { Set-Away (-not $script:away) } })
  Update-Tray
  $script:tray.Visible = $true
}

function Remove-Tray {
  if (-not $script:tray) { return }
  $script:tray.Visible = $false; $script:tray.Dispose(); $script:tray = $null
}

function Update-Tray {
  if (-not $script:tray) { return }
  $n = @($script:sessions | Where-Object { $_.State -ne 'open' }).Count
  $text = 'Wisp' + $(if ($script:away) { ' (hidden)' }) + ': ' + $(if ($n) { "$n session$(if ($n -gt 1) { 's' })" } elseif (@($script:sessions).Count) { 'Gemini app open' } else { 'no active sessions' })
  $need = @($script:sessions | Where-Object { $_.State -eq 'wait' }).Count
  if ($need) { $text += ", $need need$(if ($need -eq 1) { 's' }) you" }
  if ($script:asking) { $text = 'Wisp: a permission question is waiting' }
  $script:tray.Text = $text   # Windows allows 63 characters
  $script:trayToggle.Text = if ($script:away) { 'Show Wisp' } else { 'Hide Wisp' }
}

# Hidden: no orbs, flame, bubbles, questions or sounds. An open question waits, unanswered.
function Set-Away([bool]$on) {
  $script:away = $on
  $script:signature = $null
  if ($on) {
    Stop-Dwell
    foreach ($orb in $stack.Children) { $orb.Tag.Popup.IsOpen = $false }
    $stack.Children.Clear()
    $script:hush.Stop(); $script:held = $false
    $wisp.Tag.Popup.IsOpen = $false; $wisp.Opacity = 0.6
    if ($script:leave) { $script:leave.Close() }
  } else {
    Update-Orbs
    # nothing to show yet: come out for a moment so you can see it worked
    if (-not @($script:sessions).Count) { $script:peek = [DateTime]::UtcNow.AddSeconds(8) }
  }
  Set-Shown
  if ($script:peek -gt [DateTime]::UtcNow -and $window.IsVisible) { Show-Message "No active AI sessions. I'll come out when one starts." 7 }
  Update-Tray
}

function Set-Shown {
  $connected = @($script:tools.Keys | Where-Object { Test-Allowed $_ }).Count
  $full = $script:opt.HideFullScreen -and (Test-FullScreen)
  $empty = $connected -and -not @($script:sessions).Count -and [DateTime]::UtcNow -ge $script:peek -and -not $menu.IsOpen
  $want = if ($script:away -or $empty -or $full) { 'Hidden' } else { 'Visible' }
  if ("$($window.Visibility)" -ne $want) { $window.Visibility = $want; if ($want -eq 'Hidden') { $wisp.Tag.Popup.IsOpen = $false } }
  $script:covered = $script:away -or $full
  $want = if ($script:covered) { 'Hidden' } else { 'Visible' }
  if ($script:asking -and "$($script:asking.Visibility)" -ne $want) { $script:asking.Visibility = $want }
}

# ---- noticing changes without rereading everything ----
# Windows says when something is written in the folders of the tools you allowed. It is
# late about files a tool keeps open, so the logs in use are also asked for their time.
Add-Type -TypeDefinition @'
using System; using System.Collections.Generic; using System.IO; using System.Threading;
namespace Wisp {
  public sealed class Watcher : IDisposable {
    int changed = 1;
    readonly Dictionary<string, FileSystemWatcher> all = new Dictionary<string, FileSystemWatcher>();
    void Mark(object s, EventArgs e) { Interlocked.Exchange(ref changed, 1); }
    public bool Take() { return Interlocked.Exchange(ref changed, 0) == 1; }
    public int Count { get { return all.Count; } }
    public void Add(string dir, string filter, bool deep) {
      string key = dir + "|" + filter;
      if (all.ContainsKey(key) || !Directory.Exists(dir)) return;
      var w = new FileSystemWatcher(dir, filter);
      w.IncludeSubdirectories = deep;
      w.NotifyFilter = NotifyFilters.FileName | NotifyFilters.LastWrite | NotifyFilters.Size;
      w.Changed += Mark; w.Created += Mark; w.Deleted += Mark; w.Renamed += Mark;
      w.Error += (s, e) => Mark(s, e);
      w.EnableRaisingEvents = true;
      all[key] = w;
    }
    public void Remove(string dir, string filter) {
      string key = dir + "|" + filter; FileSystemWatcher w;
      if (all.TryGetValue(key, out w)) { all.Remove(key); w.Dispose(); }
    }
    public static void EndWithin(int ms) {
      var t = new Thread(() => { Thread.Sleep(ms); System.Diagnostics.Process.GetCurrentProcess().Kill(); });
      t.IsBackground = true; t.Start();   // a normal exit does not wait for it
    }
    public void Dispose() { foreach (var w in all.Values) w.Dispose(); all.Clear(); }
  }
}
'@
$script:watch = New-Object Wisp.Watcher
$script:live = @{}      # logs in use, with the time each was last written
$script:checked = [DateTime]::MinValue
function Use-File($file) { $file.Refresh(); $script:live[$file.FullName] = $file.LastWriteTimeUtc.Ticks }

# Watches allowed tools only. Also picks up folders that appear later.
function Sync-Watch {
  if ($script:readOnly) { return }
  $codex = Join-Path $env:USERPROFILE '.codex'
  foreach ($w in @(@('Claude', $LogRoot, '*.jsonl', $true), @('Claude', $StateDir, '*.json', $false), @('Codex', $CodexRoot, '*.jsonl', $true),
                   @('Codex', $codex, 'state_*', $false), @('Codex', $codex, 'thread_history_*', $false), @('Gemini', (Join-Path $env:USERPROFILE '.gemini\tmp'), 'session-*.json*', $true))) {
    try { if (Test-Allowed $w[0]) { $script:watch.Add($w[1], $w[2], $w[3]) } else { $script:watch.Remove($w[1], $w[2]) } } catch { }
  }
}

# Look again when something changed, or after 10 seconds anyway, since moods also depend
# on time and on which apps are open. Hidden, that is at most every 10 and at least every 30.
function Test-Due {
  $gap = ([DateTime]::UtcNow - $script:checked).TotalSeconds
  if ($script:away -and $gap -lt 10) { return $false }
  if ($script:watch.Take() -or $gap -ge $(if ($script:away) { 30 } else { 10 })) { return $true }
  foreach ($path in $script:live.Keys) { if ([IO.File]::GetLastWriteTimeUtc($path).Ticks -ne $script:live[$path]) { return $true } }
  $false
}

# Every two seconds.
function Step-Timer {
  try { if ($showEvent.WaitOne(0)) { Set-Away $false } } catch { }
  try {
    if (-not $stack.IsMouseOver -and (Test-Due)) {
      $script:checked = [DateTime]::UtcNow
      Sync-Watch
      Update-Orbs
    }
  } catch { }
  try { Step-Extras } catch { }
}

# A message you asked for: shown even in quiet mode.
function Show-Message([string]$message, [int]$seconds) {
  $wisp.Tag.Text.Text = $message
  $wisp.Opacity = 1
  [void](Open-Popup $wisp.Tag.Popup $wisp)
  $script:hush.Stop(); $script:hush.Interval = [TimeSpan]::FromSeconds($seconds); $script:hush.Start()
}

# ---- limit forecast and reset alert ----
function Format-Span([double]$seconds) {
  $t = [TimeSpan]::FromSeconds($seconds)
  if ($t.TotalDays -ge 1) { '{0}d {1}h' -f $t.Days, $t.Hours } elseif ($t.TotalHours -ge 1) { '{0}h {1}m' -f $t.Hours, $t.Minutes } else { '{0} min' -f [Math]::Max(1, $t.Minutes) }
}

# Average pace since the window opened. $null when the limit will last, or it is too early to say.
function Get-Forecast($w, [double]$length) {
  if (-not $w) { return $null }
  if ($w.window_minutes) { $length = 60 * $w.window_minutes }
  $togo = [long]$w.resets_at - [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  $gone = $length - $togo
  $used = [double]$w.used_percentage
  if ($togo -le 0 -or $gone -lt 600 -or $used -lt 5 -or $used -ge 100) { return $null }
  $last = (100 - $used) / ($used / $gone)
  if ($last -lt $togo) { $last } else { $null }
}

function Get-ForecastText($limits) {
  foreach ($pair in @(@('5-hour', $limits.five_hour, 18000), @('weekly', $limits.seven_day, 604800))) {
    $eta = Get-Forecast $pair[1] $pair[2]
    if ($null -ne $eta) { "At this pace the $($pair[0]) limit runs out in about $(Format-Span $eta)." }
  }
}

$script:windows = @{}
$script:warned = @{}
function Watch-Limits($sessions) {
  $all = @{}
  foreach ($s in $sessions) {
    $all[$s.Source] = if ($s.Source -eq 'codex') { $s.Limits } elseif ($s.Source -eq 'claude') { Get-Limits }
  }
  $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  foreach ($source in $all.Keys) {
    $tool = if ($source -eq 'codex') { 'Codex' } else { 'Claude' }
    foreach ($pair in @(@('5-hour', $all[$source].five_hour, 18000), @('weekly', $all[$source].seven_day, 604800))) {
      $w = $pair[1]; if (-not $w) { continue }
      $key = "$source $($pair[0])"
      if ([long]$w.resets_at -gt $now) {
        $script:windows[$key] = @{ At = [long]$w.resets_at; Used = [double]$w.used_percentage; Tool = $tool; Name = $pair[0] }
        # warn once per window when it looks like it will run out
        $eta = Get-Forecast $w $pair[2]
        if ($null -ne $eta -and $eta -lt $pair[2] / 4 -and $script:warned[$key] -ne [long]$w.resets_at) {
          $script:warned[$key] = [long]$w.resets_at
          Say-Wisp "At this pace your $tool $($pair[0]) limit runs out in about $(Format-Span $eta)." 8
        }
      }
    }
  }
  foreach ($key in @($script:windows.Keys)) {
    $w = $script:windows[$key]
    if ($w.At -gt $now) { continue }
    $script:windows.Remove($key)
    if ($w.Used -ge 50) {
      if ($script:opt.Sound) { [Media.SystemSounds]::Asterisk.Play() }
      Say-Wisp "Your $($w.Tool) $($w.Name) limit is full again." 10
    }
  }
}

# ---- daily recap (counted while Wisp is running) ----
function New-Day { @{ Date = (Get-Date -Format 'yyyy-MM-dd'); Sessions = @(); Seconds = 0; Tokens = 0; Last = [DateTime]::UtcNow.Ticks } }
$script:day = New-Day
if (-not $script:readOnly -and (Test-Path $script:todayFile)) {
  try {
    $d = Get-Content $script:todayFile -Raw | ConvertFrom-Json
    if ($d.Date -eq $script:day.Date) {
      $script:day = @{ Date = $d.Date; Sessions = @($d.Sessions); Seconds = [int]$d.Seconds; Tokens = [long]$d.Tokens; Last = [long]$d.Last }
    }
  } catch { }
}

function Get-Recap {
  "Today: $(@($script:day.Sessions).Count) sessions, $(Format-Span $script:day.Seconds) of AI work, about $('{0:N0}' -f $script:day.Tokens) tokens written. Counted while Wisp was running."
}

$script:counted = [DateTime]::UtcNow
$script:stored = [DateTime]::UtcNow
function Update-Day($sessions, [bool]$busy) {
  if ($script:day.Date -ne (Get-Date -Format 'yyyy-MM-dd')) { $script:day = New-Day }
  $newest = $script:day.Last
  foreach ($s in $sessions) {
    if ($s.State -eq 'open') { continue }   # an open app is not a session
    if ($script:day.Sessions -notcontains $s.Id) { $script:day.Sessions = @($script:day.Sessions) + $s.Id }
    foreach ($o in $s.Outputs) {
      if (-not $o) { continue }
      $t = ([DateTime]$o[0]).Ticks
      if ($t -gt $script:day.Last) { $script:day.Tokens += [long]$o[1]; if ($t -gt $newest) { $newest = $t } }
    }
  }
  $script:day.Last = $newest
  $at = [DateTime]::UtcNow
  if ($busy) { $script:day.Seconds += [Math]::Min(10, ($at - $script:counted).TotalSeconds) }
  $script:counted = $at
  if (($at - $script:stored).TotalSeconds -ge 60) { $script:stored = $at; Save-Json $script:todayFile $script:day }
}

# ---- break reminder ----
$script:since = $null
$script:seen = $null
$script:nudge = $null
function Watch-Break([bool]$busy) {
  $now = Get-Date
  if (-not $busy) {
    if ($script:seen -and ($now - $script:seen).TotalMinutes -ge 10) { $script:since = $null }   # you had a break
    return
  }
  if (-not $script:since -or ($script:seen -and ($now - $script:seen).TotalMinutes -ge 10)) { $script:since = $now; $script:nudge = $now.AddMinutes(90) }
  $script:seen = $now
  if ($script:opt.Breaks -and $now -ge $script:nudge) {
    $script:nudge = $now.AddMinutes(60)
    Say-Wisp "*yawn* You've been at it for $(Format-Span ($now - $script:since).TotalSeconds). Stretch?" 10
    $grow = New-Object Windows.Media.Animation.DoubleAnimation($wisp.Width, ($wisp.Width * 1.5), (Seconds 1.2))
    $grow.AutoReverse = $true; $grow.FillBehavior = 'Stop'
    $wisp.BeginAnimation([Windows.FrameworkElement]::HeightProperty, $grow)
  }
}

# ---- full screen ----
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, UIAutomationClient, UIAutomationTypes
Add-Type -Name Screen2 -Namespace Wisp -MemberDefinition @'
public struct RECT { public int Left, Top, Right, Bottom; }
[DllImport("user32.dll")] public static extern System.IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern bool GetWindowRect(System.IntPtr h, out RECT r);
[DllImport("user32.dll")] public static extern bool IsZoomed(System.IntPtr h);
[DllImport("user32.dll")] public static extern int GetClassName(System.IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(System.IntPtr h, out uint pid);
'@

function Test-FullScreen {
  $h = [Wisp.Screen2]::GetForegroundWindow()
  if ($h -eq [IntPtr]::Zero -or [Wisp.Screen2]::IsZoomed($h)) { return $false }
  $owner = [uint32]0; [void][Wisp.Screen2]::GetWindowThreadProcessId($h, [ref]$owner)
  if ($owner -eq $PID) { return $false }
  $class = New-Object Text.StringBuilder 64; [void][Wisp.Screen2]::GetClassName($h, $class, 64)
  if ("$class" -in 'Progman', 'WorkerW', 'Shell_TrayWnd') { return $false }   # the desktop itself
  $r = New-Object Wisp.Screen2+RECT
  if (-not [Wisp.Screen2]::GetWindowRect($h, [ref]$r)) { return $false }
  $b = [Windows.Forms.Screen]::FromHandle($h).Bounds
  $r.Left -le $b.Left -and $r.Top -le $b.Top -and $r.Right -ge $b.Right -and $r.Bottom -ge $b.Bottom
}

# ---- jump to the exact tab ----
# Selects the one tab whose title mentions the project. Does nothing if none or several do.
function Select-Tab($hwnd, [string]$project) {
  if (-not $project) { return }
  $root = [Windows.Automation.AutomationElement]::FromHandle($hwnd)
  $isTab = New-Object Windows.Automation.PropertyCondition ([Windows.Automation.AutomationElement]::ControlTypeProperty), ([Windows.Automation.ControlType]::TabItem)
  $hits = @($root.FindAll([Windows.Automation.TreeScope]::Descendants, $isTab) |
    Where-Object { $_.Current.Name.IndexOf($project, [StringComparison]::OrdinalIgnoreCase) -ge 0 })
  if ($hits.Count -eq 1) { $hits[0].GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select() }
}

# ---- Gemini CLI (experimental) ----
# Follows the format published in Gemini CLI's source: one JSON record per line in newer
# versions, one JSON document in older ones. Kept: message id and kind, times, model,
# token counts and tool names. Message text is not kept.
function Get-GeminiStats($file) {
  Use-File $file
  $key = "$($file.FullName)|$($file.LastWriteTimeUtc.Ticks)"
  $hit = $script:cache[$file.FullName]
  if ($hit -and $hit.Key -eq $key) { return $hit }
  $all = New-Object Collections.Specialized.OrderedDictionary
  $add = {
    param($m)
    if (-not $m.id -or $m.type -notin 'user', 'gemini') { return }
    $at = $null; if ($m.timestamp) { $at = ([DateTimeOffset]$m.timestamp).UtcDateTime }
    $all["$($m.id)"] = @{ Type = $m.type; At = $at; Model = $m.model; Tokens = $m.tokens; Tools = @($m.toolCalls | Where-Object { $_ } | ForEach-Object { "$($_.name)" }) }
  }
  if ($file.Extension -eq '.json') {
    try { foreach ($m in (Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json).messages) { & $add $m } } catch { }
  } else {
    foreach ($line in (Read-Tail $file.FullName)) {
      try {
        $e = $line | ConvertFrom-Json
        if (-not $e) { continue }
        if ($e.'$rewindTo') {   # you went back: that message and all after it are gone
          $ids = @($all.Keys); $from = [Math]::Max(0, [Array]::IndexOf($ids, "$($e.'$rewindTo')"))
          for ($i = $from; $i -lt $ids.Count; $i++) { $all.Remove($ids[$i]) }
        } elseif ($e.'$patch') { foreach ($id in $e.'$patch'.removeIds) { $all.Remove("$id") } }
        elseif ($e.'$set') { if ($null -ne $e.'$set'.messages) { $all.Clear(); foreach ($m in $e.'$set'.messages) { & $add $m } } }
        elseif ($e.id) { & $add $e }   # written again with the same id when it changes
        else { foreach ($m in $e.messages) { & $add $m } }
      } catch { }
    }
  }
  $st = @{ Key = $key; Messages = @($all.Values) }
  $script:cache[$file.FullName] = $st
  $st
}

function Get-GeminiSessions {
  $base = Join-Path $env:USERPROFILE '.gemini\tmp'
  if (-not (Test-Path $base)) { return }
  $now = (Get-Date).ToUniversalTime()
  # an old .json that was continued has a .jsonl beside it
  $files = Get-ChildItem $base -Recurse -Filter 'session-*.json*' -File |
    Where-Object { $_.LastWriteTimeUtc -gt $now.AddMinutes(-$ActiveMinutes) -and ($_.Extension -eq '.jsonl' -or ($_.Extension -eq '.json' -and -not (Test-Path -LiteralPath "$($_.FullName)l"))) } |
    Sort-Object CreationTimeUtc, Name | Select-Object -Last 4
  foreach ($f in $files) {
    $messages = @((Get-GeminiStats $f).Messages)
    if (-not $messages.Count) { continue }
    $replies = @($messages | Where-Object { $_.Type -eq 'gemini' -and $_.Tokens })
    $last = $replies | Select-Object -Last 1
    $end = $messages[-1]
    $used = [long]$last.Tokens.total
    $age = ($now - $f.LastWriteTimeUtc).TotalSeconds
    # a reply that called a tool is followed by another reply
    $state = if ($age -gt 600) { 'sleep' } elseif ($end.Type -eq 'user') { 'think' } elseif ($age -gt 120) { 'idle' } elseif ($end.Tools.Count) { 'tool' } else { 'done' }
    $calls = 0; foreach ($m in $messages) { if ($m.At -and ($now - $m.At).TotalSeconds -le 60) { $calls += $m.Tools.Count } }
    if ($state -in 'think', 'tool' -and $calls -ge 6) { $state = 'turbo' }
    $window = 1000000
    $left = [Math]::Max(0, [int](100 - 100 * $used / $window))
    $outputs = @(foreach ($m in $replies) { if ($m.At) { ,@($m.At, [int]$m.Tokens.output) } })
    $out = 0; foreach ($o in $outputs) { if (($now - $o[0]).TotalMinutes -le 5) { $out += $o[1] } }
    # tmp\<project>\chats\session-...: older versions use a long code instead of a name
    $name = $f.Directory.Parent.Name
    [pscustomobject]@{
      Id = $f.BaseName; Source = 'gemini'; Project = $(if ($name -match '^[0-9a-f]{32,}$' -or $f.Directory.Name -ne 'chats') { 'gemini' } else { $name }); Branch = $null; Model = $last.Model; State = $state
      Used = $used; Window = $window; Left = $left; Low = ($left -lt 15); Soon = $false
      Tool = $(if ($end.Tools.Count) { $end.Tools[-1] }); Calls = $calls; Rate = [int]($out / 5); Errors = 0
      CachedShare = $(if ($used) { [int](100 * $last.Tokens.cached / $used) } else { 0 })
      Minutes = [int]($now - $f.CreationTimeUtc).TotalMinutes; Outputs = $outputs
    }
  }
}

# ---- Gemini desktop app: open or not, nothing more ----
# Looks at the running program and its window. None of its files are opened. A browser
# showing Gemini is another program, so it never counts.
function Get-GeminiApp {
  [Diagnostics.Process]::GetProcessesByName('Gemini') | Where-Object { $_.MainWindowHandle -ne 0 -and $_.Path -like '*\Google\Gemini\*' } | Select-Object -First 1
}

function Get-GeminiAppSession {
  if (-not (Test-Allowed 'GeminiApp') -or -not (Get-GeminiApp)) { return }
  [pscustomobject]@{
    Id = 'app-gemini'; Source = 'gemini-app'; App = $true; Project = 'Gemini app'; Branch = $null; Model = $null; State = 'open'
    Used = 0; Window = 0; Left = 100; Low = $false; Soon = $false; Tool = $null; Calls = 0; Rate = 0; Errors = 0; CachedShare = 0; Minutes = 0; Outputs = @()
    Limits = $null; LimitsAt = $null; Note = "Wisp only sees that this app is open. Activity, model, tokens and limits aren't available."
  }
}

# ---- bubbles and cards that stay on screen ----
# Returns the target's corners and the work area of its screen, in window units.
function Get-ScreenBox($target) {
  $m = [Windows.PresentationSource]::FromVisual($window).CompositionTarget.TransformFromDevice
  $a = $m.Transform($target.PointToScreen((New-Object Windows.Point 0, 0)))
  $b = $m.Transform($target.PointToScreen((New-Object Windows.Point $target.ActualWidth, $target.ActualHeight)))
  $s = [Windows.Forms.Screen]::FromPoint((New-Object Drawing.Point ([int]$target.PointToScreen((New-Object Windows.Point 0, 0)).X), ([int]$target.PointToScreen((New-Object Windows.Point 0, 0)).Y))).WorkingArea
  $lo = $m.Transform((New-Object Windows.Point $s.Left, $s.Top)); $hi = $m.Transform((New-Object Windows.Point $s.Right, $s.Bottom))
  @{ Left = $a.X; Top = $a.Y; Right = $b.X; Bottom = $b.Y; MinX = $lo.X; MinY = $lo.Y; MaxX = $hi.X; MaxY = $hi.Y }
}

# Above the target if there is room, otherwise below; never past a screen edge.
# With $beside (the orb's open card) it sits next to that instead of covering it.
function Open-Popup($popup, $target, $beside) {
  try {
    $popup.Child.Measure((New-Object Windows.Size ([double]::PositiveInfinity), ([double]::PositiveInfinity)))
    $w = $popup.Child.DesiredSize.Width; $h = $popup.Child.DesiredSize.Height
    $t = Get-ScreenBox $target
    if ($beside) {
      $x = $beside.X - $w - 6; if ($x -lt $t.MinX) { $x = $beside.X + $beside.Width + 6 }
      $y = if ($t.Top - $t.MinY -gt $beside.Height) { $beside.Y + $beside.Height - $h } else { $beside.Y }
    } else {
      $x = ($t.Left + $t.Right - $w) / 2
      $y = $t.Top - $h - 4; if ($y -lt $t.MinY) { $y = $t.Bottom + 4 }
    }
    $x = [Math]::Max($t.MinX + 4, [Math]::Min($x, $t.MaxX - $w - 4))
    $y = [Math]::Max($t.MinY + 4, [Math]::Min($y, $t.MaxY - $h - 4))
    $popup.IsOpen = $false
    $popup.Placement = 'AbsolutePoint'; $popup.HorizontalOffset = $x; $popup.VerticalOffset = $y
    $popup.IsOpen = $true
    New-Object Windows.Rect $x, $y, $w, $h
  } catch { $popup.IsOpen = $true }
}

# ---- the Wisp visits an orb you rest on ----
$script:dwell = $null
$script:advised = @{}
function Start-Dwell($panel) { $script:dwell = @{ Panel = $panel; Since = [DateTime]::UtcNow; Said = $false; Card = $null } }
function Stop-Dwell {
  if ($script:dwell -and $script:dwell.Said -and -not $script:held) { $wisp.Tag.Popup.IsOpen = $false; $wisp.Opacity = 0.6 }
  $script:dwell = $null
}

# Advice for one session, the most pressing first. Each visit moves to the next.
function Get-Advice($s) {
  $p = $s.Project
  $tips = @()
  if ($s.App) {
    $n = [int]$script:advised[$s.Id]; $script:advised[$s.Id] = $n + 1
    $tips = $(if ($s.State -eq 'think') { "$p is working. A good moment to plan your next request." } else { "$p is open. Click the orb to jump to it." }), "Start a new chat for a new topic. Long chats drift and cost more.", "Never paste passwords or API keys into a chat.", "Say what a good answer looks like before you ask."
    return $tips[$n % $tips.Count]
  }
  if ($s.State -eq 'wait') { $tips += "$p is waiting for your answer. Click the orb to go there." }
  if ($s.State -eq 'stuck') { $tips += "$p hit $($s.Errors) errors in a row. Paste the exact error, or point it to the right file." }
  if ($s.Left -lt 25) { $tips += "Only $($s.Left)% context left here. Run /compact, or ask for a short handover note and start fresh." }
  $limits = if ($s.Source -eq 'codex') { $s.Limits } elseif ($s.Source -eq 'claude') { Get-Limits }
  $tips += @(Get-ForecastText $limits)
  if ($s.State -eq 'done') { $tips += "$p just finished. Read the diff and run it before you move on." }
  if ($s.State -eq 'turbo') { $tips += "$p is going full speed. Glance at what it is doing before it goes far." }
  if ($s.State -eq 'think' -or $s.State -eq 'tool') { $tips += "$p is busy. A good moment to write down your next request." }
  if ($s.State -eq 'idle' -or $s.State -eq 'sleep') { $tips += "$p is quiet. If the task is done, commit it and close the session." }
  if ($s.Branch -in 'main', 'master') { $tips += "You're on $($s.Branch). A new branch makes experiments easy to undo." }
  if ($s.Left -ge 25 -and $s.Left -lt 60) { $tips += "Context is filling up ($($s.Left)% left). Finish this task before starting another here." }
  if ($s.Minutes -ge 90) { $tips += "This session is $(Format-Span (60 * $s.Minutes)) old. Fresh sessions stay sharper." }
  if ($s.CachedShare -ge 60) { $tips += "$($s.CachedShare)% comes from cache here, so follow-ups on the same task are cheap." }
  $tips += "Ask $p for a quick summary of what changed. It helps you catch surprises."
  $n = [int]$script:advised[$s.Id]
  $script:advised[$s.Id] = $n + 1
  $tips[$n % $tips.Count]
}

# Called each frame while you rest on an orb: after a moment, speak once.
function Step-Dwell {
  $d = $script:dwell
  if (-not $d -or $script:quiet) { return }
  if (-not $d.Panel.IsMouseOver) { Stop-Dwell; return }
  if ($d.Said -or ([DateTime]::UtcNow - $d.Since).TotalSeconds -lt 2.2) { return }
  $d.Said = $true
  $script:hush.Stop()
  $wisp.Tag.Text.Text = Get-Advice $d.Panel.Tag.Session
  $wisp.Opacity = 1
  [void](Open-Popup $wisp.Tag.Popup $wisp $d.Card)
}

# ---- open AI apps that keep no readable log ----
# Only checks that the app has a window, and when its history file was last written.
# Nothing inside the file is opened or read.
$script:oldLimits = @{ At = [DateTime]::MinValue; Limits = $null; Stamp = $null }
function Get-LastCodexLimits {
  if (([DateTime]::UtcNow - $script:oldLimits.At).TotalSeconds -lt 60) { return $script:oldLimits }
  $script:oldLimits.At = [DateTime]::UtcNow
  if (Test-Path $CodexRoot) {
    foreach ($f in @(Get-ChildItem $CodexRoot -Recurse -Filter *.jsonl -File | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 3)) {
      $st = Get-CodexStats $f
      if ($st.Limits) { $script:oldLimits.Limits = ConvertTo-Limits $st.Limits; $script:oldLimits.Stamp = $f.LastWriteTime; break }
    }
  }
  $script:oldLimits
}

# Reads the app's thread records with the SQLite that ships with Windows, read-only.
# The queries name every column: folder, branch, model, token total, times and turn
# status. Titles, prompts and messages are never selected.
Add-Type -Name Db -Namespace Wisp -MemberDefinition @'
[DllImport("winsqlite3.dll")] static extern int sqlite3_open_v2(byte[] f, out System.IntPtr db, int flags, System.IntPtr vfs);
[DllImport("winsqlite3.dll")] static extern int sqlite3_busy_timeout(System.IntPtr db, int ms);
[DllImport("winsqlite3.dll")] static extern int sqlite3_prepare_v2(System.IntPtr db, byte[] sql, int n, out System.IntPtr st, System.IntPtr tail);
[DllImport("winsqlite3.dll")] static extern int sqlite3_step(System.IntPtr st);
[DllImport("winsqlite3.dll")] static extern int sqlite3_column_count(System.IntPtr st);
[DllImport("winsqlite3.dll")] static extern System.IntPtr sqlite3_column_text(System.IntPtr st, int i);
[DllImport("winsqlite3.dll")] static extern int sqlite3_column_bytes(System.IntPtr st, int i);
[DllImport("winsqlite3.dll")] static extern int sqlite3_finalize(System.IntPtr st);
[DllImport("winsqlite3.dll")] static extern int sqlite3_close(System.IntPtr db);
public static System.Collections.Generic.List<string[]> Query(string file, string sql) {
  var rows = new System.Collections.Generic.List<string[]>();
  System.IntPtr db, st = System.IntPtr.Zero;
  if (sqlite3_open_v2(System.Text.Encoding.UTF8.GetBytes(file + "\0"), out db, 1, System.IntPtr.Zero) != 0) { sqlite3_close(db); return rows; }
  try {
    sqlite3_busy_timeout(db, 200);
    if (sqlite3_prepare_v2(db, System.Text.Encoding.UTF8.GetBytes(sql + "\0"), -1, out st, System.IntPtr.Zero) != 0) return rows;
    while (sqlite3_step(st) == 100) {
      var row = new string[sqlite3_column_count(st)];
      for (int i = 0; i < row.Length; i++) {
        var p = sqlite3_column_text(st, i);
        if (p == System.IntPtr.Zero) continue;
        var bytes = new byte[sqlite3_column_bytes(st, i)];
        System.Runtime.InteropServices.Marshal.Copy(p, bytes, 0, bytes.Length);
        row[i] = System.Text.Encoding.UTF8.GetString(bytes);
      }
      rows.Add(row);
    }
    return rows;
  } finally { sqlite3_finalize(st); sqlite3_close(db); }
}
'@

function Get-CodexThreads {
  $dir = Join-Path $env:USERPROFILE '.codex'
  $state = Get-ChildItem $dir -Filter 'state_*.sqlite' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
  $history = Get-ChildItem $dir -Filter 'thread_history_*.sqlite' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
  if (-not $state) { return }
  foreach ($db in $state, $history) { if ($db -and (Test-Path "$($db.FullName)-wal")) { Use-File (New-Object IO.FileInfo "$($db.FullName)-wal") } }
  $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  $since = $now - 60 * $ActiveMinutes
  $sql = "select id, cwd, model, git_branch, tokens_used, created_at, updated_at from threads where archived = 0 and ifnull(thread_source, 'user') = 'user' and updated_at > $since order by updated_at desc limit 4"
  foreach ($r in [Wisp.Db]::Query($state.FullName, $sql)) {
    $id = $r[0] -replace "[^0-9a-fA-F-]", ''
    $turn = $null
    if ($history) { $turn = [Wisp.Db]::Query($history.FullName, "select status, started_at, completed_at from thread_turns where thread_id = '$id' order by started_at desc limit 1") | Select-Object -First 1 }
    $age = $now - [long]$r[6]
    $mood = if ($turn -and $turn[0] -eq 'inProgress' -and $age -lt 600) { 'think' }
            elseif ($turn -and $turn[2] -and $now - [long]$turn[2] -le 120) { 'done' }
            elseif ($age -gt 600) { 'sleep' } else { 'idle' }
    @{ Id = $id; Cwd = $r[1]; Model = $r[2]; Branch = $r[3]; Tokens = [long]$r[4]; Minutes = [int](($now - [long]$r[5]) / 60); State = $mood
       Running = $(if ($mood -eq 'think' -and $turn[1]) { [int](($now - [long]$turn[1]) / 60) } else { 0 }) }
  }
}

function New-AppSession([string]$id, [string]$name, [string]$state, $limits, $at) {
  [pscustomobject]@{
    Id = $id; Source = 'codex'; App = $true; Project = $name; Branch = $null; Model = $null; State = $state
    Used = 0; Window = 0; Left = 100; Low = (Test-Limits $limits).Low; Soon = (Test-Limits $limits).Soon
    Tool = $null; Calls = 0; Rate = 0; Errors = 0; CachedShare = 0; Minutes = 0; Outputs = @()
    Limits = $limits; LimitsAt = $at; Note = 'Open now. No project activity recorded lately.'
  }
}

function Get-AppSessions($logged) {
  if (-not (Test-Allowed 'Codex')) { return }
  $open = @(Get-Process 'ChatGPT', 'ChatGPT Classic' -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 })
  if (-not $open.Count) { return }
  if (@($open | Where-Object ProcessName -eq 'ChatGPT').Count) {
    $last = Get-LastCodexLimits
    $threads = @(try { Get-CodexThreads } catch { })
    foreach ($t in $threads) {
      $name = if ($t.Cwd) { Split-Path $t.Cwd -Leaf } else { 'ChatGPT' }
      $known = @($logged | Where-Object { $_.Source -eq 'codex' -and $_.Id -like "*$($t.Id)" })
      if ($known.Count) {   # its log has an orb already: the app knows the state better
        $known[0].State = $t.State
      } else {
        $s = New-AppSession $t.Id $name $t.State $last.Limits $last.Stamp
        $s.Model = $t.Model; $s.Branch = $t.Branch; $s.Minutes = $t.Minutes
        $s.Note = "Model: {0}`nBranch: {1}`nTokens used in this thread: {2:N0}" -f $t.Model, $t.Branch, $t.Tokens
        if ($t.State -eq 'think') { $s.Note += "`nWorking on this turn for $($t.Running) min" }
        $s
      }
    }
    if (-not $threads.Count -and -not @($logged | Where-Object Source -eq 'codex').Count) {
      New-AppSession 'app-chatgpt' 'ChatGPT' 'idle' $last.Limits $last.Stamp
    }
  }
  if (@($open | Where-Object ProcessName -eq 'ChatGPT Classic').Count) {
    New-AppSession 'app-chatgpt-classic' 'ChatGPT Classic' 'idle' $null $null
  }
}

# Runs with every refresh.
function Step-Extras {
  $sessions = @($script:sessions)
  $busy = [bool]@($sessions | Where-Object { $_.State -in 'think', 'tool', 'turbo', 'stuck' }).Count
  Update-Day $sessions $busy
  Watch-Limits $sessions
  Watch-Break $busy
  Set-Shown
  # a new question waits until Wisp is on screen
  if (-not $script:covered) { Request-Access }
  Update-Tray
}

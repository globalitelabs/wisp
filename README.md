<img src="docs/logo.svg" width="96" alt="Wisp logo">

# Wisp

Floating orbs for Windows that show what your AI coding sessions are doing, so you know when one is working, finished or waiting for you.

![Ten Wisp orbs, one in each mood, using made-up sessions](docs/overlay.png)

*Rendered in demo mode with made-up sessions. From left: idle, asleep, thinking, running a tool, full throttle, struggling, needs you, done, running low, reset soon.*

Wisp is a free, open source, unofficial tool. It is not affiliated with or endorsed by Anthropic, OpenAI or Google.

**Contents:** [Supported tools](#supported-tools) · [Features](#features) · [Reading the orbs](#reading-the-orbs) · [Requirements](#requirements) · [Install](#install) · [First start](#first-start-and-permissions) · [Hide and quit](#hidden-icons-hiding-and-quitting) · [Start with Windows](#start-with-windows) · [Settings](#settings) · [Plan limits](#plan-limits) · [Privacy](#privacy) · [How it works](#how-it-works) · [Troubleshooting](#troubleshooting) · [Uninstall](#uninstall) · [Known limits](#known-limits) · [Contributing](#contributing) · [License](#license)

## Supported tools

| | Claude Code | Codex and the ChatGPT desktop app | Gemini CLI | Gemini desktop app |
|---|---|---|---|---|
| Status | Supported | Supported | **Experimental**, tested only with made-up files | **Open or not**, nothing more |
| Orbs at once | Up to 8 | Up to 4 from logs, plus up to 4 app threads | Up to 4 | 1 |
| Working, done, idle | Yes | Yes | Estimated from its session file | No |
| Model and tokens | Yes | Yes | Yes | No |
| "Needs you" | Yes | No | No | No |
| "Struggling" | Yes | No | No | No |
| Plan limits | Only from Claude Code in a terminal, see [Plan limits](#plan-limits) | Yes, from its own logs | No | No |

Gemini CLI is Google's terminal tool. Wisp reads both its current `.jsonl` session files and the older `.json` ones.

The Gemini desktop app gets one still orb while its window is open; click it to bring the app up. Wisp found no session log to read for it, so it cannot tell whether Gemini is working or finished. The orb does not count in the recap, break reminder or messages.

Websites (claude.ai, chatgpt.com, gemini.google.com) are not detected, also when a browser shows them in a window of their own.

## Features

- **One orb per session** active in the last 30 minutes. With no sessions, nothing is on screen, only the icon by the clock.
- **Two rings per orb** for your 5-hour and weekly limits, where the tool reports them.
- **Hover card** with project, branch, model, context left, current tool, tool calls, output speed, cache share, session age, limits and reset times.
- **Click an orb** to bring up the terminal, editor or app its session runs in. If exactly one tab there is named after the project, that tab is selected too.
- **Wisp, a small flame** that drifts between the orbs. Rest on an orb and it flies over with advice for that session. Hover it for a tip, click it for another.
- **Alerts:** a sound when a session starts waiting for you, and short messages when a session finishes, needs you, or a limit is filling too fast or is full again.
- **Forecast** of whether your average pace will use up a limit before it resets.
- **Today's recap:** sessions, AI working time and tokens written, counted while Wisp runs.
- **Break reminder** after 90 minutes of AI work without a 10 minute pause.
- **Stays out of the way:** orbs are faded until you hover them, and everything hides during full-screen apps.

## Reading the orbs

### Moods

| Look | Meaning |
|---|---|
| Slow breathing, rare blink | Idle: finished more than 2 minutes ago |
| Dim with "z z" | Asleep: nothing for 10 minutes |
| One spark | Thinking |
| Two sparks | Running a tool |
| Four fast sparks, pink | Full throttle: 6 or more tool calls in a minute |
| Shaking, red | Struggling: 3 or more tool errors in a row |
| Amber ripple | Needs you |
| Green, drifting sparks | Done |
| Flashing red ring | Running low: context under 15%, or a plan limit 90% used |
| Gold sparks | A plan limit resets within 15 minutes |
| Still, no ring | Open: the Gemini desktop app is open. What it is doing is not known |

### Rings

- **Outer ring:** what is left of the 5-hour limit. Without limit data it shows context left instead.
- **Inner ring:** what is left of the weekly limit. Not shown without limit data.
- **Gold dot on a ring:** how much of that time window is left. If the ring reaches past its dot, the limit should last until the reset.

### Colours

The centre is orange for Claude, green for Codex and ChatGPT, and blue for Gemini.

## Requirements

- Windows with Windows PowerShell 5.1, which is built in. Wisp is developed on Windows 11; Windows 10 is untested.
- At least one of the tools above.

There is nothing else to install, and no administrator rights are needed.

## Install

1. Get the files. Either download the repository as a ZIP and extract it, or clone it:

   ```powershell
   git clone https://github.com/globalitelabs/wisp.git
   ```

2. In that folder, run:

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\install.ps1
   ```

It is a good habit to read a script before you run it. This one:

- copies Wisp to `%LOCALAPPDATA%\Wisp`
- backs up `~/.claude/settings.json`, then adds Wisp's hooks to it. Your other hooks are kept. Without Claude Code this step is skipped; run the installer again if you add it later.
- adds a shortcut to your own Startup folder
- starts Wisp

Claude Code sessions that were already open may need a restart before they report to Wisp.

| Option | Effect |
|---|---|
| `-StatusLine` | Also collects Claude plan limits, see [Plan limits](#plan-limits) |
| `-NoAutoStart` | Does not add the Startup shortcut |
| `-NoLaunch` | Does not start Wisp now |
| `-InstallDir <folder>` | Installs somewhere else |
| `-Uninstall` | Removes the hooks, status line and shortcut |

**To update,** get the new files, run the install command again, then choose Reload Wisp in the menu. Your settings are kept.

**To try it without installing,** run demo mode, which shows one made-up orb per mood and reads no sessions:

```powershell
powershell -ExecutionPolicy Bypass -File .\wisp.ps1 -Demo
```

Or open `prototype/index.html` in a browser for a simple preview with made-up data.

## First start and permissions

Wisp asks one question, once: may it follow your AI tools? One click covers all the tools above, including ones you install later. Until you answer, it only checks whether a tool's folder exists or its program is open.

- **Allow:** your sessions appear as orbs.
- **Not now:** nothing is read, and Wisp does not ask again. Only the flame shows. To allow it later, right-click Wisp and choose **Connected tools**, then **Allow all**.

You can also switch single tools on or off under **Connected tools**. A tool you switched there keeps that choice.

If the question is open while you hide Wisp, it waits unanswered until you bring Wisp back.

## Hidden icons, hiding and quitting

Whenever Wisp runs, its icon is in the notification area. Windows usually puts it with the hidden icons, behind `^` by the clock.

- **Click the icon** to hide or show Wisp.
- **Right-click the icon** for Hide or Show, Reload and Quit. Quit here closes Wisp at once.
- **Quit Wisp...** in Wisp's own menu asks whether to hide, quit or cancel.

While hidden, Wisp shows no orbs, flame, messages or questions and makes no sound. The icon's tooltip still says how many sessions are open and whether one needs you.

Only one Wisp runs at a time for each Windows user, whichever folder or shortcut you start it from. Starting it again brings up the one already running. Demo mode is separate and can run beside it.

## Start with Windows

The installer turns this on for your Windows user. Switch it under right-click, **Start with Windows**. Turned off there, it stays off after a reinstall. Switching it off in Task Manager works too.

To start Wisp by hand, press Win+R, enter `shell:startup` and open the Wisp shortcut, or run:

```powershell
powershell -WindowStyle Hidden -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\Wisp\wisp.ps1"
```

## Settings

Right-click any orb or the flame. Drag an orb to move the row. Choices are remembered, except a dragged position.

| Menu item | What it does |
|---|---|
| Today's recap | Shows today's totals |
| Size | Small, Medium, Large |
| Position | Any corner of the screen |
| Faded visibility | How visible orbs are at rest: Faint, Normal, Clear, Solid |
| Wisp size | Small, Medium, Big, Huge |
| Flame colour | Aurora, Ember, Mint, Frost |
| Connected tools | Allow all, or switch single tools on or off |
| Sounds | Sound when a session needs you or a limit is full again |
| Hide during full screen | Hides Wisp while a full-screen app is in front |
| Break reminders | On or off |
| Quiet Wisp | The flame stays put and says nothing by itself |
| Start with Windows | On or off |
| Reload Wisp | Restarts Wisp. Double-clicking the flame does the same |
| Quit Wisp... | Hide, quit or cancel |

## Plan limits

**Codex** writes its limits to its own logs, so they appear by themselves.

**Claude Code** passes its limits only to a status line. Add `-StatusLine` to the install command to use Wisp's. This needs a plan that reports limits (Pro or Max) and Claude Code running in a terminal; the desktop app is not known to run status lines. If you already have a status line, Wisp leaves it alone and cannot show Claude limits.

Limits are as fresh as the tool's last report. The hover card says when that was.

## Privacy

Everything stays on your computer. Wisp makes no network requests, has no accounts and sends no usage data.

### What it reads

Only for tools you allowed:

| Tool | Files | What is kept |
|---|---|---|
| Claude Code | The end of recent logs in `~/.claude/projects` | Folder, branch, model, token counts, tool names, error counts, times |
| Codex | The first line and the end of recent logs in `~/.codex/sessions` | The same, plus plan limits |
| ChatGPT desktop app | Two databases in `~/.codex`, opened read-only | Thread id, folder, branch, model, token total, times and turn status. Titles and messages are never requested |
| Gemini CLI | Recent session files in `~/.gemini/tmp` | Project name, model, token counts, tool names, times |
| Gemini desktop app | None of its files | Whether its window is open |

**Please note:** these files hold your conversations next to the numbers. Wisp has to load the files into memory to find the numbers, but it never keeps, shows or sends your prompts, replies, commands or tool output. It never opens credential files.

Wisp also looks at which AI apps are open and whether a full-screen window is in front. When you click an orb, it looks at the tab names of that one window.

### What it saves

In `%LOCALAPPDATA%\Wisp`:

| File | Contents |
|---|---|
| `settings.json` | Your choices |
| `today.json` | Date, session ids, working time and token count for today |
| `state\` | Per Claude session id: its last state, the process id of its window, its context size. When Wisp starts, it removes those of sessions untouched for 30 days. Also Claude's last reported limits |

Wisp's hooks, status line, shortcut and reload start Windows PowerShell by its full path in the Windows system folder, so a file named `powershell` in a project you open can't run in its place.

Outside that folder, it changes only `~/.claude/settings.json` (its hooks and optional status line, with a backup next to it) and its own Startup shortcut.

**The hooks work separately from the permission question.** Once installed, they write a session's state to the `state` folder even if you chose Not now; Wisp just doesn't read it. Uninstall to stop them.

## How it works

Wisp is a set of PowerShell scripts that draw with WPF, which is part of Windows.

- **Logs** tell it what each session is doing.
- **Claude Code hooks** report events such as a permission question. That is how Wisp knows a session needs you.
- **Monitoring:** Windows tells Wisp when files change in the folders of allowed tools. Those notices can be late for files a tool keeps open, so Wisp also checks the times of the logs in use every 2 seconds. It rereads only when something changed, or after 10 seconds. While hidden it looks at most every 10 seconds.

On one 12-core PC, Wisp used about 3 to 6% of a single core while visible and under 1% while hidden, with about 140 to 185 MB of memory.

### Files

| File | Purpose |
|---|---|
| `wisp.ps1` | The overlay: orbs, rings, flame, Claude and Codex logs |
| `wisp-extras.ps1` | Settings, permissions, tray icon, monitoring, forecast, recap, Gemini and ChatGPT app |
| `wisp-hook.ps1` | Claude Code hook: records a session's state |
| `wisp-status.ps1` | Optional Claude Code status line: records plan limits |
| `install.ps1` | Install, update and uninstall |
| `claude.path`, `openai.path`, `wisp.ico` | Logo outlines and icon |
| `docs/` | Logo and picture for this page |
| `prototype/index.html` | Browser preview with made-up data |

### Options for testing

| Option of `wisp.ps1` | Effect |
|---|---|
| `-Demo` | One made-up orb per mood |
| `-List` | Prints the sessions it finds in the tools you allowed, then exits |
| `-Hidden` | Starts hidden |
| `-Snapshot <file.png>` | Draws one picture and exits. Use it with `-Demo` so no real project names show |
| `-ActiveMinutes <n>` | How long a quiet session keeps its orb, normally 30 |

## Troubleshooting

| Problem | Try |
|---|---|
| Nothing on screen | Look for the icon behind `^`. If its tooltip says "no active sessions", use an AI tool and wait a few seconds. If it says "hidden", click it. |
| A tool has no orbs | Check right-click, Connected tools. Sessions quiet for 30 minutes are dropped. |
| Never shows "Needs you" | This works for Claude Code only. Run the installer, then restart the Claude Code session. |
| No Claude limits | See [Plan limits](#plan-limits). |
| Clicking an orb opens the wrong window | Wisp learns a session's window when you send a prompt. Send one, then try again. |
| Stuck or odd display | Double-click the flame, or choose Reload Wisp. |
| "Running scripts is disabled" | Use the full command with `-ExecutionPolicy Bypass`. A company policy can still block it. |
| Claude Code settings look wrong | Restore the newest `settings.json.wisp-backup-...` in `~/.claude`. |

## Uninstall

1. Right-click Wisp's hidden icon and choose Quit.
2. Run:

   ```powershell
   powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\Wisp\install.ps1" -Uninstall
   ```

3. Delete `%LOCALAPPDATA%\Wisp`. If you like, also delete the `settings.json.wisp-backup-...` files in `~/.claude`.

## Known limits

- Claude's logs do not say how big the context window is. Without the status line, Wisp assumes 200,000 tokens, or 1 million once a session uses more than that.
- For the Gemini desktop app, Wisp shows only that it is open.
- Codex, ChatGPT and Gemini cannot report "Needs you".
- Clicking a Gemini CLI orb does nothing, because its window is not known.
- Wisp depends on log formats that these tools can change at any time. An update to one of them can break its orbs.
- Each Claude Code hook starts a short PowerShell process, which can slow tool calls slightly.
- If Wisp is ended by force, Windows may show its old icon until you move the pointer over it.
- Not tested yet: a real Gemini CLI, Windows 10, several monitors, and unusual display scaling.

## Contributing

Issues and pull requests are welcome.

- **Never attach real logs, settings or screenshots of your own sessions.** They can contain project names and conversations. Use demo mode for pictures.
- Keep it small: Windows PowerShell 5.1, no extra downloads, no network requests.
- Never save or show message text, commands or tool output. If a change reads anything new, say so in the permission question and under [Privacy](#privacy).
- There is no automated test suite. Before a pull request, check that every script parses, run demo mode, and try your change with a real session:

  ```powershell
  Get-ChildItem *.ps1 | ForEach-Object { $e = $null; [void][Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$null, [ref]$e); "$($_.Name): $($e.Count) errors" }
  ```

- If you change how the orbs look, update `prototype/index.html` to match.
- Testing Wisp with Gemini CLI or on Windows 10 would be especially helpful.

## License

[MIT](LICENSE) for Wisp's code. Logo outlines come from [LobeHub's icon set](https://github.com/lobehub/lobe-icons), also MIT; see [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md). Brand marks belong to their owners and are not covered by Wisp's license.

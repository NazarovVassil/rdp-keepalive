# rdp-keepalive on Windows 11

The Windows build of this tool does the same thing the macOS build does: once
every 5–10 minutes it moves the pointer into the remote desktop and clicks the
Windows Start button twice, one second apart, so the RDP session does not time
out. Everything below is the Windows side; the macOS guide stays in
[`README.md`](README.md).

## Quick start

```powershell
powershell -ExecutionPolicy Bypass -File .\build.ps1
.\bin\rdp-keepalive.exe --sessions      # is a session visible and can it be clicked?
.\bin\rdp-keepalive.exe --probe         # move the pointer to the target, no click
.\bin\rdp-keepalive.exe --once          # one real click pair
powershell -ExecutionPolicy Bypass -File .\install.ps1 -Anchor top-left
```

`install.ps1` measures the Start button with you — hover it in the connected
session and press Enter — then remembers that point and starts the logon task.
See [Remembered settings](#remembered-settings) for the file it writes.

Stop it with:

```powershell
powershell -ExecutionPolicy Bypass -File .\uninstall.ps1
```

`ExecutionPolicy Bypass` is only needed on machines whose policy blocks local
scripts; nothing here is signed.

The build produces two binaries with the compiler that ships with Windows
(`%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe`), targeting .NET
Framework 4.8, which Windows 11 installs by default. No SDK, no NuGet, no
runtime download:

| Binary | Purpose |
|---|---|
| `bin\rdp-keepalive.exe` | the tool |
| `bin\rdp-keepalive-launcher.exe` | starts the tool with no console window; used by the task |

## How the point is computed

```
screen point = session area corner + (offset × --scale)
```

The **session area** is the exact area the remote desktop paints into:

- On Windows App and mstsc the remote desktop lives in an `IHWindowClass` child
  window (`Input Capture Window`). When it exists, its client rectangle is used,
  so a tab strip or title bar above it cannot shift the offset.
- Otherwise the top-level client rectangle is used. Unlike macOS there is no
  title-bar guesswork and no `--titlebar`: `GetClientRect` already excludes all
  chrome.

The **anchor** is the corner the offset is measured from. It defaults to
`bottom-left`, because the taskbar usually lives at the bottom of the Windows
desktop. Windows 11 centres its taskbar icons by default, though, so the Start
button is *not* in the corner — measure it rather than trusting the defaults:
`install.ps1` does this for you, and `--capture` prints the number by hand.

A remote desktop whose taskbar runs along the **top** puts the Start button in
the top-left corner instead. Pass the anchor to the installer and it measures
and stores the offset from that corner:

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1 -Anchor top-left
```

With a top-left anchor the offset is the same whether the client is windowed or
full screen, because the remote desktop starts at the session corner in both
cases. That is also what the macOS defaults (`27,38`) assume.

| Mode | Offset | Default |
|---|---|---|
| Full screen (session area covers a display) | `--at` | `27,18` from the bottom-left |
| Windowed / maximised | `--at-windowed` | `27,18` from the bottom-left |

If your remote desktop puts its taskbar somewhere else (a top panel, a
macOS-style dock, a Linux host), switch corners and reuse the macOS numbers:

```powershell
.\bin\rdp-keepalive.exe --anchor top-left --at 27,38 --once
```

The geometry is re-read on **every cycle, and once more right before the
click**, so moving, resizing, maximising or un-maximising the session is picked
up automatically. `--capture` prints the offset for the current pointer in both
anchors, which is the reliable way to find the numbers on a remote desktop with
unusual scaling:

```powershell
# hover the real Start button in the session, then:
.\bin\rdp-keepalive.exe --capture
```

## Running as a logon task

`install.ps1` copies the binary to
`%LOCALAPPDATA%\Programs\rdp-keepalive` and registers a Scheduled Task named
`rdp-keepalive` that runs that copy:

- it starts at logon, as you, in your interactive session (`RunLevel Limited`),
- it is restarted by the Task Scheduler if the process ever exits,
- it starts `rdp-keepalive-launcher.exe`, which starts the program with no
  console window, so nothing flashes at logon,
- it keeps running until you run `uninstall.ps1`.

The task deliberately points outside the checkout. A folder that carries a Low
integrity label — a sandboxed workspace, for example — stamps that label on
every file built inside it, and Windows then starts such a binary at low
integrity, where it cannot move the pointer over a normal client window. See
[Integrity of the binary](#integrity-of-the-binary).

```powershell
$env:INTERVAL_MIN='4m'; $env:INTERVAL_MAX='9m'; powershell -ExecutionPolicy Bypass -File .\install.ps1
Get-ScheduledTask rdp-keepalive | Format-List State
```

Create the task from a **normal** PowerShell or Terminal window. A restricted
shell (for example an agent sandbox running at low integrity) cannot talk to the
Task Scheduler and reports `Access denied`.

Useful installer switches:

| Switch | Meaning |
|---|---|
| `-Anchor bottom-left\|top-left` | corner the measured offset is taken from |
| `-At x,y`, `-AtWindowed x,y` | skip measuring and store these offsets |
| `-IntervalMin t`, `-IntervalMax t` | cadence to store (also read from `INTERVAL_MIN`/`INTERVAL_MAX`) |
| `-CriticalMax t` | ceiling for a cycle while you keep working (also `CRITICAL_MAX`) |
| `-NoProbe` | do not offer to measure |
| `-Startup` | skip Task Scheduler and install a Startup-folder shortcut |
| `-Force` | store `--force` |

If Task Scheduler refuses the registration, the installer falls back to a
Startup-folder shortcut on its own; `uninstall.ps1 -Purge` removes the task or
shortcut, the installed binaries and the settings file.

A short cadence is useful while checking the behaviour, and the ceiling has to
come down with it or a typing pause will defer for the default 14 minutes:

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1 -NoProbe -Anchor top-left `
    -At 61,83 -IntervalMin 10s -IntervalMax 30s -CriticalMax 60s
```

Re-running `install.ps1` stops the running service before replacing the
binaries, then re-registers the task, so a reinstall interrupts clicking for a
moment.

## Remembered settings

The program reads its settings from `%LOCALAPPDATA%\rdp-keepalive\config`, which
`install.ps1` writes, so a manual run needs no flags:

```powershell
& 'C:\Users\VNazarov\AppData\Local\Programs\rdp-keepalive\rdp-keepalive.exe' --probe
```

```ini
# rdp-keepalive settings, written by install.ps1
anchor=top-left
at=61,83
at-windowed=61,83
interval-min=5m
interval-max=10m
```

Precedence, lowest first: built-in defaults, that file, `INTERVAL_MIN` /
`INTERVAL_MAX`, then command-line flags. `--config <path>` reads a different
file; an explicit path that does not exist is an error rather than a silent
fallback.

A key is an option name without the leading dashes (`at-windowed=61,83`).
`--sessions` states what is in effect and where it came from:

```
settings       anchor top-left, at 61,83, at-windowed 61,83 (from C:\Users\…\rdp-keepalive\config)
```

`(from defaults)` means no settings file was found.

## What it records

The service writes **no progress log**. A cycle that works produces nothing on
disk: the routine lines (`started: service …`, `waiting 412s`, `sent a click
pair at …`, `skipped: …`) go to stderr, which only an interactive run can see.

Only failures reach a file, appended to
`%LOCALAPPDATA%\Programs\rdp-keepalive\rdp-keepalive.log` (next to the program;
`%TEMP%` if that is not writable), rotated past 1 MB:

| Entry | Meaning |
|---|---|
| `blocked: cannot inject input: …` | integrity levels differ, so no click was sent |
| `blocked: input injection was refused` | `SendInput` inserted nothing |
| `System.…Exception: …` with a stack | an unhandled exception |

The file is absent until something fails, so its existence is itself the signal
that something went wrong. Delete it freely; the next failure recreates it.

For diagnosis without a log, ask the program directly: `--sessions` reports the
session, the integrity levels and the effective settings, and `--once` prints
what it did and returns an exit code.

## Permissions: integrity levels, not Accessibility

macOS gates synthetic input behind the Accessibility grant; Windows instead
compares **integrity levels** (User Interface Privilege Isolation). A
medium-integrity process can click a medium-integrity window, but nothing
normal can click a window that runs elevated.

The tool checks this before the first click and reports both sides by SID:

```powershell
.\bin\rdp-keepalive.exe --sessions
# permission     blocked (this process is low S-1-16-4096, the client is medium S-1-16-8192)
```

Fix it by starting both programs at the same level — normally that means simply
running both without "Run as administrator". `--force` skips the check and
attempts the click anyway (Windows will silently drop it if the levels really
differ).

### Integrity of the binary

A process inherits the integrity label of the executable when that label is
lower than the caller's. Building inside a folder labelled Low therefore makes
every later run low, whatever shell started it, and the symptom is easy to
misread: `SendInput` reports success, the pointer never moves and no click
arrives.

`build.ps1` clears the label when it can, and `install.ps1` copies the binary
out of the checkout, which is enough in practice. To check or repair a binary by
hand:

```powershell
icacls .\bin\rdp-keepalive.exe
# ... Mandatory Label\Low Mandatory Level:(I)(NW)   <- wrong

icacls .\bin\rdp-keepalive.exe /setintegritylevel Medium
```

An agent sandbox runs at low integrity, so it can see the session window and
measure it, but it cannot inject input into your normal-integrity client, and a
binary it builds starts low until the label is cleared from a normal shell.

## Detecting the session

A window counts as a session when it belongs to a client executable, is not
minimised, and is not one of the known connection-manager windows. The
client executables are `mstsc`, `msrdc`, `windowsapp` and `rdclient` by
default; `--client-executable` overrides the list (comma separated) for other
clients.

Session vs connection manager is decided in this order:

1. class `TscShellContainerClass` → session (both mstsc and Windows App use it
   for a connected session, whatever the title says),
2. a known connection-manager title (`Windows App`, `Microsoft Remote Desktop`,
   `Remote Desktop Connection`, `Connection Center`, `Remote Desktop`) →
   connection manager,
3. an empty title → ignored,
4. anything else → session.

`--session-window <substring>` replaces rules 1–4 with "only windows whose title
matches count", and `--sessions` always shows the verdict per window:

```
permission     allowed
client         running

PID    ROLE                  BOUNDS                TITLE
2384   session               0,0 1920x1080         MY-PC - User Name
9004   connection manager    120,80 980x620        Windows App

sessions 1, connection managers 1, ignored 0
```

A minimised session window is reported as `session (minimised)` and is never
clicked: restoring it would steal focus, so the tool skips the cycle instead.

## Timing and mouse-awareness

Each cycle picks a fresh uniform random wait between `--interval-min` and
`--interval-max` (defaults `5m` and `10m`), writes the chosen wait to stderr,
then performs the click pair. Durations accept plain seconds or an `s`/`m`/`h`
suffix.

Before clicking the tool requires **5 seconds without input**, measured through
`GetLastInputInfo`. That API counts mouse *and* keyboard input, which is a
deliberate difference from macOS (mouse only): if you are typing, the click
waits.

The quiet wait has a hard ceiling. A click takes focus for a moment, so while
you keep typing or moving the tool waits instead of interrupting — but never
past `--critical-max` (14 minutes by default), measured from the start of the
cycle. At that point it clicks regardless, so a long working session cannot let
the session time out. `--interval-max` no longer stacks with the wait: the
ceiling is the only upper bound.

Passing `--idle-timeout` lowers the ceiling for that run, which is the option to
reach for when you would rather it clicked sooner than wait for a pause. The
record names which branch fired — `ceiling of Ns reached, clicking anyway`.

`--once` performs one cycle immediately, without the initial interval wait,
under the same budget rule.

## Restoring the desktop

A click activates the client window, so by default the tool puts things back
afterwards: the pointer returns to where it was and focus returns to the window
that had it before the click. Windows only lets the foreground thread change the
foreground window, so the tool briefly joins that input queue with
`AttachThreadInput` when the plain call is refused.

```ini
# keep the pointer and focus where the click left them
restore=no
```

Focus is not restored when the previous window has closed, when it belongs to a
process at a higher integrity level, or in `--mode move`, which exists to move
the pointer. `--restore no` disables the whole behaviour.

## Options

Same names and defaults as the macOS build unless noted; `--help` prints this
list.

| Option | Default | Meaning |
|---|---|---|
| `--anchor a` | `bottom-left` | Corner the offset is measured from (`top-left` for a taskbar along the top) |
| `--at x,y` | `27,18` | Offset from the anchor when full screen |
| `--at-windowed x,y` | follows `--at` | Offset when windowed |
| `--point x,y` | — | Absolute screen coordinate, overrides `--at` |
| `--scale f` | `1` | Multiply the offset when the session is scaled |
| `--gap sec` | `1` | Delay between the opening and closing click |
| `--clicks n` | `2` | Clicks per cycle in `--mode click` |
| `--interval-min t` | `5m` | Shortest random wait between cycles |
| `--interval-max t` | `10m` | Longest random wait between cycles |
| `--critical-max t` | `14m` | Hard ceiling for a cycle while input continues, from the cycle's start |
| `--interval t` | — | Fixed wait, overrides the range |
| `--idle t` | `5s` | Required quiet without keyboard or mouse input; `0` disables the wait |
| `--idle-timeout t` | ceiling | Lower the ceiling for one run |
| `--mode pair\|click\|move\|key` | `pair` | Action per cycle |
| `--button left\|right\|middle` | `left` | Mouse button |
| `--key k` | `shift` | Key used by `--mode key` |
| `--window str` / `--pid n` | — | Pick a specific client when several are open |
| `--session-window str` | — | Only windows whose title matches count as sessions |
| `--client-executable e` | `mstsc,msrdc,windowsapp,rdclient` | Client process names |
| `--sessions` | — | Show how client windows are classified, then exit |
| `--list` | — | List visible windows, then exit |
| `--once` | — | One cycle, then exit |
| `--probe` | — | Move the pointer to the target, no click |
| `--capture` | — | Print pointer, session area and both offsets |
| `--at-only` | — | With `--capture`: print just `x,y` for the anchor |
| `--config path` | `%LOCALAPPDATA%\rdp-keepalive\config` | Settings file |
| `--duration t` | — | Stop after this long |
| `--force` | — | Skip the integrity-level check |
| `--restore yes\|no` | `yes` | Put the pointer and focus back after clicking |
| `--hide-console` | — | Hide this console window at startup |
| `--help` | — | Show the option list |

macOS-only options are accepted so shared scripts do not break: `--titlebar` is
ignored with a note, and `--request-permission` prints nothing because Windows
has no permission prompt.

Exit codes are the macOS ones: `0` ok · `2` input blocked · `3` no session
window · `4` skipped (target covered) · `1` usage error.

## Notes and caveats

- **Start button location.** Windows 11 centres its taskbar icons, so the Start
  button is usually *not* in a corner: measure it. `install.ps1` does this as
  part of installing, and `--capture` prints the number by hand.
- **Focus.** A click activates the client window, so it takes focus from whatever
  you are doing. `--mode move` exercises the session without clicking.
- **DPI and multi-monitor.** The process is per-monitor DPI aware and injects
  absolute coordinates across the whole virtual desktop, so secondary monitors
  with negative coordinates and mixed scaling work.
- **Windows App vs mstsc.** Both are recognised, including the Windows App's
  input-capture child window. If a future build renames the window or the
  process, `--sessions` and `--client-executable` cover it.
- **Sleep.** A sleeping machine still drops the session; Windows' own power plan
  or `powercfg` is the equivalent of macOS's `caffeinate`.
- **Rebuilding** replaces the binaries in `bin\`. The installed copy in
  `%LOCALAPPDATA%\Programs\rdp-keepalive` only changes when you run
  `install.ps1` again, and the task picks that copy up then; no permission has to
  be re-granted.
- **A session must be visible.** A minimised client is skipped rather than
  restored, because restoring would steal focus.
- **Reinstalling stops the service.** The installer stops the task and any
  surviving process before replacing the binaries, so plan for a short gap where
  nothing clicks.

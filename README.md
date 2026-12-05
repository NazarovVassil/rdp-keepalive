# rdp-keepalive

This is a background service for macOS and Windows 11 that keeps a Microsoft
Windows App (formerly Remote Desktop) session from timing out by clicking the
Windows Start button: a left click opens the Start menu, a left click one
second later closes it again.

It runs as a background service until you stop it, and waits a **random 5 to
10 minutes** between click pairs. Before every cycle it checks that a session
is actually connected; if none is, it skips the click and waits for the next
check. It also keeps its hands off the pointer while you are using it.

The click point is given relative to the **session's top-left corner**, so it
lands on the same spot regardless of where the client window sits on screen.
The window is rediscovered on every cycle, so moving or resizing it is fine.

## Platforms

| Platform | Source | Build | Service | Guide |
|---|---|---|---|---|
| macOS 13+ | `rdp-keepalive.swift` | `./build.sh` | `./install.sh` (launchd agent) | this file |
| Windows 11 | `rdp-keepalive.cs` | `build.ps1` | `install.ps1` (logon task) | [README.windows.md](README.windows.md) |

The Windows build needs nothing installed beyond Windows itself: it compiles
with the C# compiler that ships in `%WINDIR%\Microsoft.NET\Framework64` and
targets the .NET Framework 4.8 runtime Windows 11 already has. It clicks the
same Start button, but measures the offset from the session corner while the
Windows 11 taskbar centres its icons, so the installer measures the button
instead of assuming a position.

On Windows, start here:

```powershell
powershell -ExecutionPolicy Bypass -File .\build.ps1
powershell -ExecutionPolicy Bypass -File .\install.ps1 -Anchor top-left
```

[`README.windows.md`](README.windows.md) covers measuring the button, the
remembered settings file, the log, and the integrity-level rule that replaces
the macOS Accessibility grant. Prebuilt Windows binaries are attached to
[releases](https://github.com/NazarovVassil/rdp-keepalive/releases).

## Quick start

```sh
./build.sh                    # compile (needs the Command Line Tools)
./bin/rdp-keepalive --probe   # move the pointer to the target, no click
./bin/rdp-keepalive --once    # one real click pair
./install.sh                  # start the service (runs until uninstalled)
```

Stop it with:

```sh
./uninstall.sh
```

## Running as a service

`./install.sh` writes a launchd agent at
`~/Library/LaunchAgents/com.local.rdp-keepalive.plist` and starts it. The agent:

- starts automatically at login (`RunAtLoad`),
- is restarted by launchd if it ever crashes (`KeepAlive`),
- keeps running until you run `./uninstall.sh` or boot it out,
- stays completely silent: no log file, no periodic output, no status lines.

```sh
INTERVAL_MIN=4m INTERVAL_MAX=9m ./install.sh   # different random window
launchctl print gui/$(id -u)/com.local.rdp-keepalive | head -20
```

If `./install.sh` fails to register the agent:

- `125: Domain does not support specified action` — this shell is not attached
  to your graphical login session (SSH, or a terminal spawned by a background
  agent). The plist is still written and starts at the next login. To start it
  now, run the script from Terminal.app on the Mac, or enter your session
  through root:
  `sudo launchctl asuser $(id -u) launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.local.rdp-keepalive.plist`
- `5: Input/output error` — three common causes. Root may not target your
  `gui/` domain directly (`sudo launchctl bootstrap gui/…` always fails this
  way; use the `launchctl asuser` form above). The caller may be a sandboxed
  app that cannot talk to launchd. Or the job lives on an external volume,
  which launchd may refuse — use `./install.sh --system`.

`./install.sh` offers the sudo retry itself when run in a terminal.

Before installing, the script offers to **probe the Start button**. It moves
the pointer to the current target and asks whether it landed on the button:

- `Y` — accept the current offset (`27,38` full screen, `32,32` windowed)
- `m` — measure by hand: hover the real Start button in the session, press
  Enter, and the script reads the pointer and stores the offset for the
  detected mode. This works even when synthetic input is blocked.
- `s` — skip

The mode (full screen or windowed) is detected automatically and only that
offset is updated. `--no-probe` skips the question, and it is skipped anyway
when there is no terminal (scripts, launchd).

**Home directory on an external volume?** launchd may refuse to load a job
whose plist or program lives there (`5: Input/output error`), even from the
right domain. Install the system-wide layout instead, which keeps both files on
the boot volume while still running the job as you:

```sh
./install.sh --system    # binary: /usr/local/bin/rdp-keepalive
                         # plist:  /Library/LaunchAgents/com.local.rdp-keepalive.plist
```

`./uninstall.sh` removes either layout.

To run it in the foreground instead, just execute the binary; it stays up until
Ctrl-C or SIGTERM.

## Active session check

At the start of every cycle the service looks for a *connected session window*
and only clicks when it finds one. If not, it skips the cycle silently and
sleeps until the next interval. Three idle states are handled:

| State | Action |
|---|---|
| Client not running | none |
| Only the PC list / connection manager open | none |
| No session window (minimised, other desktop, …) | none |

`--sessions` reports the same decision on demand when you want to see it.

The connection manager is recognised by its window title (`Windows App`,
`Microsoft Remote Desktop`, `Connection Center`). Run `--sessions` to see the
verdict for every window the client owns:

```
$ ./bin/rdp-keepalive --sessions
accessibility  granted
client         running

PID    ROLE                  BOUNDS                TITLE
2051   session               0,0 1920x1080         MY-PC - User Name
2052   connection manager    120,80 980x620        Windows App

sessions 1 · connection managers 1 · ignored 0
```

If your client titles its PC list differently, force the split with
`--session-window <substring>` (only matching windows count as sessions).

## Stable signature

macOS ties the Accessibility grant to the binary's code signature. By default
the tool is ad-hoc signed, which means every rebuild looks like a different
program and the grant is lost.

Run once to create a self-signed certificate and sign with it:

```sh
./signing/setup.sh       # asks for sudo to trust the certificate
```

From then on `./build.sh` signs every build with that identity, so the
Accessibility grant survives rebuilds and reinstalls. The certificate and key
live in your login keychain; remove them with `security delete-certificate`.

If `setup.sh` says codesign still cannot see the identity, open Keychain
Access, select `rdp-keepalive signing`, and set **Trust › Code Signing** to
*Always Trust*.

## Permission (required)

macOS only delivers synthetic clicks to processes with **Accessibility**
permission:

1. System Settings › Privacy & Security › Accessibility
2. Add the app you launch from (Terminal, iTerm, …) **and** the
   `bin/rdp-keepalive` binary when it runs as the launchd service.
3. Re-run the command. Without it you get exit code 2 and nothing happens.

Running as the service, the tool asks macOS itself for permission at startup:
the system shows its *"rdp-keepalive wants to control this computer"* alert and
registers the binary in the Accessibility list, so adding it by hand is not
needed — just toggle the entry it creates. `--request-permission` does the same
on demand.

## How the point is computed

```
screen point = session top-left + (offset × --scale)
```

The window's state and position are read again **on every cycle, and once more
right before the click** (after the mouse-quiet wait), so moving, resizing or
maximising the client is picked up automatically. The offset itself depends on
the mode the window is in:

| Mode | Offset | Default |
|---|---|---|
| Full screen (window covers a display) | `--at` | `27,38` |
| Windowed / maximised | `--at-windowed` | `32,32` |

They differ because a windowed client adds title-bar chrome and usually scales
the remote desktop, so the same Start button sits at a different distance from
the window's top-left.

The session top-left is found in this order:

1. The window's content area via the Accessibility API (exact, when permitted),
   including the `AXFullScreen` flag.
2. Full-screen client detected by geometry → the whole display, no chrome.
3. Otherwise the window frame plus `--titlebar` points of client chrome
   (default 28).

## Timing

Each cycle picks a fresh uniform random wait between `--interval-min` and
`--interval-max` (defaults `5m` and `10m`), writes the chosen wait to stderr,
then performs the click pair. Durations accept plain seconds or an `s`/`m`/`h`
suffix: `45`, `45s`, `5m`, `1h`.

Use `--interval 90s` for a fixed wait instead of a range.

## Mouse-aware clicking

A synthetic click moves the pointer and takes focus for a moment, so the tool
refuses to do it while you are working. At click time it requires **5 seconds
without mouse or keyboard input** (movement, buttons, scrolling, key presses,
modifier changes). It polls every 50 ms until you stop, then clicks.

The wait is capped: once `--idle-timeout` has passed (default: the maximum
interval, 10 min), it normally clicks anyway so the session cannot time out
because you happened to be busy. While you are still typing or moving, the click
is deferred by at most one more interval (grace), and then it goes ahead. That
grace exists so a click does not land mid-sentence; the cap exists so the
session cannot time out.

| Option | Default | Meaning |
|---|---|---|
| `--idle t` | `5s` | Required input quiet before clicking; `0` disables the wait |
| `--idle-timeout t` | interval max | Stop waiting after this long, plus one interval of grace while input continues |

## Verifying the coordinates

If the pointer does not land on Start, measure it instead of guessing:

```sh
# hover the real Start button in the session, then:
./bin/rdp-keepalive --capture
```

It prints the pointer position, the detected session origin and the offset
between them — pass that offset to `--at`:

```sh
./bin/rdp-keepalive --at 52,46 --once
```

`--capture` needs no permissions and sends no input.

## Options

| Option | Default | Meaning |
|---|---|---|
| `--at x,y` | `27,38` | Offset from the session's top-left when full screen |
| `--at-windowed x,y` | `32,32` | Offset from the session's top-left when windowed |
| `--point x,y` | — | Absolute screen coordinate, overrides `--at` |
| `--scale f` | `1` | Multiply `--at` when the session is scaled |
| `--titlebar pt` | `28` | Chrome height, only when the content area is not detected |
| `--gap sec` | `1` | Delay between the opening and closing click |
| `--clicks n` | `2` | Clicks per cycle |
| `--interval-min t` | `5m` | Shortest random wait between cycles |
| `--interval-max t` | `10m` | Longest random wait between cycles |
| `--interval t` | — | Fixed wait, overrides the range |
| `--idle t` | `5s` | Wait for this much mouse quiet before clicking |
| `--idle-timeout t` | interval max | Stop waiting for the mouse after this long |
| `--mode pair\|click\|move\|key` | `pair` | Action per cycle |
| `--button left\|right\|middle` | `left` | Mouse button |
| `--window str` / `--pid n` | — | Pick a specific client when several are open |
| `--session-window str` | — | Only windows whose title matches count as sessions |
| `--sessions` | — | Show how client windows are classified, then exit |
| `--once` | — | One cycle, then exit |
| `--duration t` | — | Stop after this long |
| `--probe` | — | Move pointer to target, no click |
| `--capture` | — | Print pointer / session origin / offset |
| `--list` | — | List visible windows |
| `--request-permission` | — | Show macOS's Accessibility prompt, then exit |
| `--force` | — | Skip the Accessibility permission check |

Exit codes: `0` ok · `2` no Accessibility permission · `3` no session window ·
`4` skipped (target covered) · `1` usage error.

## Notes and caveats

- **Start button location.** On stock Windows 10/11 the Start button is at the
  *bottom* left. `(27,38)` from the top only matches if the taskbar is at the
  top (or the client shows a Start-like control there). Run `--probe` once to
  confirm before trusting the timer.
- **Session detection is title-based.** A window counts as a session unless its
  title is one of the known connection-manager names. If your client changes
  that title, `--sessions` shows it and `--session-window` fixes it.
- **Focus.** A click activates the client window, but the pointer returns to
  where it was and the previously frontmost app gets focus back immediately
  afterwards. `--no-restore-focus` (or `--restore no`) leaves the pointer and
  focus where the click left them, matching the Windows build. `--mode move`
  generates pointer activity without clicking.
- **Sleep.** If the Mac sleeps the session still drops. Run
  `caffeinate -dism` alongside it, or add `caffeinate` to the agent.
- **Rebuilding** replaces the binary. Without `./signing/setup.sh` the new
  binary is ad-hoc signed, so you must re-approve Accessibility after every
  rebuild; with it, the grant persists.
- Requires macOS 13+ and the Command Line Tools (`xcode-select --install`).
  The build script keeps its module cache inside `.build/` because the system
  cache location is not writable in restricted environments.

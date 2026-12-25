# OneStage command line

The app's binary is also its command-line tool: `onestage <command> [args…]` sends a command to the running app,
prints the answer and exits. With no command it runs the app. Homebrew links it as `onestage`; with the `.dmg`:

```sh
sudo ln -sf /Applications/OneStage.app/Contents/MacOS/OneStage /usr/local/bin/onestage
```

Link it rather than copying it: a copy fails its signature check.

## Commands

```
onestage palette                   Opens the palette to search windows and commands; again, closes it.
onestage list                      Every window and group in the sidebar's order, the active ones included.
onestage find <query>              The window or group best matching a text, by title or app.
onestage activate <window>         Shows a window, with its group.
onestage group <window> <other>    Puts two single windows side by side, the first on the left.
onestage ungroup [window]          Splits a group into two windows again.
onestage close [window]            Presses the window's close button, as the sidebar's does (and quits its app, if that's set).
onestage reorder <window> <index>  Moves a window or group to a place in the sidebar (0 is the top). Switches to the Manual order.
onestage fullSize                  Gives the focused window of the active group the whole main area, or puts it back beside the other one.
onestage zoomIn [window]           Gives a window of a group the whole main area (switching to it first).
onestage zoomOut [window]          Puts a full-size window back beside the other one.
onestage focusNext                 Shows the next window or group down the sidebar.
onestage focusPrevious             Shows the previous window or group up the sidebar.
onestage focusLeft                 Focuses the left window of the active group.
onestage focusRight                Focuses the right window of the active group.
onestage moveUp                    Moves the active window or group up the sidebar. Switches to the Manual order.
onestage moveDown                  Moves the active window or group down the sidebar. Switches to the Manual order.
onestage moveLeft                  Puts the focused window of the active group on the left.
onestage moveRight                 Puts the focused window of the active group on the right.
onestage settings                  Opens OneStage's Settings.
onestage pause                     Stops managing windows and restores the ones put away; again, resumes.
onestage quit                      Restores the windows put away and quits OneStage.
```

- **Windows** are window IDs from `onestage list`. A group has no ID of its own: either of its windows addresses it.
- A `[window]` left out means the active (focused) one.
- `reorder`, `moveUp` and `moveDown` switch the sidebar to the Manual order first, keeping the order as shown.
- `zoomIn` on a window that isn't showing switches to its group first.
- `focusNext` and `focusPrevious` walk down and up the sidebar, wrapping around.
- `fullSize`, `zoomIn`, `zoomOut`, `moveLeft` and `moveRight` need "Keep maximised" on; with it off OneStage never moves or
  resizes windows.
- `settings`, `pause` and `quit` also work while OneStage is paused.
- `onestage help <command>` shows one command; `onestage --version` needs no running app.

## Output

Plain text by default, one tab-separated line per window:

```
<id>  <* if active, else ->  <the group's window IDs, or ->  <app, or - for a group>  <title>
```

```sh
$ onestage list
21771	*	-	Claude	TODO.md — Claude
22973	-	22973,17659	-	Finder + Cra
21750	-	-	Code	window-one
```

`--json` prints JSON instead (indented on a terminal, one line when piped), with snake_case keys: `id`, `is_group`,
`children`, `title`, `app`, `bundle_id`, `active`, and `position` (the tile's place in the sidebar, 0 at the top, or
`null` for the active window when it has no tile).

The exit code is 0 on success and 1 on an error; the message goes to stderr ("OneStage isn't running.", "No window 123.",
"Usage: …", "Unknown command: focusNxt. Did you mean focusNext?").

## Protocol

The app listens on a UNIX domain socket, `~/Library/Application Support/OneStage/OneStage.sock`, readable only by you.
Each connection carries one request line and one response line of JSON:

```sh
printf '{"command":"activate","args":["21750"]}\n' | nc -U ~/Library/Application\ Support/OneStage/OneStage.sock
```

```json
{"status":"success"}
{"status":"success","entries":[{"active":true,"app":"Claude","bundle_id":"com.anthropic.claudefordesktop","children":[],"id":21771,"is_group":false,"position":null,"title":"TODO.md — Claude"}]}
{"status":"error","error":"No window 123. `list` shows the IDs."}
```

`find` answers with `entry`, `list` with `entries`, other commands with neither.

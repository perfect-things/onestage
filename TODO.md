# TODO

- [x] preparation for publishing repo & package (folder rename left: `window-one` keeps the session history):
	- ideate a better app name. (if nothing better comes up, maybe `slide-deck-wm`?)
	- rename the app, folder, and any references in the app, code & docs
	- create a github repo & push
	- verify the github workflows for publishing
	- prepare the homebrew tap (update https://github.com/perfect-things/homebrew-tap)
	- publish & release

- [x] optimization & improvements (findings: `docs/kiwidesk-review.md`) - check this repo and see if we can borrow any improvements: https://github.com/KiwiCanopy/KiwiDesk

- [x] Refactoring (findings and what's left: `docs/refactoring-review.md`): review the app against performance, usability and architecture, and see if we can improve the code quality & health, make it modular, reusable, etc.

- [ ] add a way to toggle a "full-size" mode for a focused window that is inside a split group which would temporarily make it take the whole space (leaving the other window behind it). - consider whether it's better to do this one before or after the `API & command palette` task (below) is implemented.

- [ ] API & command palette:
	- app needs to be available to be controlled externally (from scripts, apple shortcuts, and other apps),
	- this could be either CLI tool, or url sheme (unless there's another - better way?)
	- app should expose some commands to these external calls, e.g.
		- `list` - would list all windows/groups  in the sidebar, in the current order, with the following (not sure what's the best format here. maybe for scripts it could be some plain text, with `--json` option to return json?):
			- some sort of `ID`
			- `is_group` (true | false)
			- (if is_group is true) `children` - an array of child windows' IDs
			- `title` - window title if it's a single window, group title (same as it shows in the sidebar) if it's a group
			- (if not a group) source `app_name`
			- source app `bundle_id` (would this be useful? do we have that?)
			- `active` (true | false)
			- anything else?
		- `activate [win/group ID]`
		- `group [win ID] [win ID]` - to make a group of 2 windows
		- `ungroup [group ID]`
		- `close [win/group ID]` - would trigger the same close action that the `x` button in the sidebar does now (respecting the "quit if no windows" option user set)
		- `reorder` - not sure what's the easiest way for that. maybe `reorder [win/group ID] [position idx (0-n)]`
		- `zoomIn [win ID]` and `zoomOut [win ID]` - would toggle the "expanded" state for a window in a group (like terminal multiplexers often do: make a pane temporarily full-size)
		- `find [query]` - would try to find a window by text and would return a single object (similar to the one returned by list)
		- anything else?

	- [ ] these (and maybe other?) actions should also be available as commands in the app that:
		- the user would be able to assign a keyboard shortcut to them
		- would be listed in the command palette
		- some would behave differently than the ones available externally (e.g. `group` called from a cmd palette or via keyboard shortcut would not expect the user to provide a window ID, but rather present a list of windows for the user to pick from)
		- some commands that should be available:
			- `Focus next` / `Focus previous` - switch to the next/prev window or a group (navigating the sidebar list up or down)
			- `Focus left` / `Focus right` - switch to `left`/`right` window in a split
			- `Move up` / `Move down` - would move the current active window/group up/down in the sidebar (reordering)
			- `Move left` / `Move right` - swaps windows in the currently active group
			- `Zoom in` / `Zoom out` - toggle "full-size" for the currently focused window in a group
			- `Group with...` - should move the current window (must be a single window not a group) to the left, and in the right side - show a list of available windows to add to the group
			- `Ungroup` - same as the button in the sidebar groups does - split the group
			- `Find...` - would present a search field (like a spotlight) to filter windows/groups by text query, and [Enter] key would switch to the selected one.



# Later down the line:
- Simplify Settings & Functionality - review the options and see which ones are not useful/needed.

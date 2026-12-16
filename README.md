# MinuteBar

A local macOS menu bar app for a short task list, a countdown, and a stopwatch. The task workflow is inspired by [ToDoBar](https://github.com/menubar-apps/ToDoBar).

Open **MinuteBar.app** and click its checkmark in the menu bar, or press **Control–Shift–Space**. The menu bar shows the pinned task or the first open task. The ellipsis menu has alternate shortcuts, separate visibility settings for task titles and the clock, and Quit.

- **Tasks** support Return to add, a checkbox to complete or reopen, double-click to edit, a pin for the menu bar, and drag to reorder. Select a row and press Option–Up or Option–Down to move it, or Delete to remove it.
- **Timer** accepts minutes, `M:SS`, or `H:MM:SS`, up to 23:59:59. Use 1-, 5-, 15-, or 25-minute presets, or enter a duration. Pause, resume, reset, and repeat the last countdown. Starting a new timer replaces the current countdown. Enable notifications when macOS asks to receive a timer alert. MinuteBar plays the system beep if notification permission is unavailable.
- **Stopwatch** shows tenths of a second, supports pause and resume, and records both lap splits and cumulative times. Reset clears the session and laps.

Each clock has a **Task** picker. **Current** uses the pinned or first open task when you start the clock. Choose another task or **No task** for a standalone session. A started clock keeps its task when you pin, reorder, rename, or complete a task. Two clocks can run together on different tasks. Pause one before starting or resuming the other on the same task.

The task row shows time accumulated from both clocks. Pause, reset, and countdown expiry save the elapsed span. Starting a replacement countdown saves the previous span before switching. A task with an attached session stays in the list until its clock is reset. Reset preserves the time already tracked.

The menu bar shows an active or finished countdown ahead of an active stopwatch, alongside the clock’s linked task. Closing the panel keeps both clocks running. The clocks account for sleep, and running clocks recover on relaunch. If the countdown expires while the Mac is asleep or the app is quit, MinuteBar alerts after waking or reopening.

## Build and verify

Requires macOS 13 or later, Xcode Command Line Tools, and Rust with Cargo, rustfmt, and Clippy. Rust owns task and clock behavior and the on-disk state. A thin AppKit interface provides the native popover, global hotkey, and notification delivery. The release uses system frameworks and has no packaged runtime or web assets. MinuteBar builds the popover on first open and schedules clock updates only for a visible clock or an impending timer alert.

```sh
make check
make package
make smoke
```

`make package` builds for the current Mac, generates the bundled icon, and writes an app, ZIP, and SHA-256 file under `dist/`. `make smoke` needs a logged-in macOS graphical session. It exercises AppKit controls, menu bar titles, table reorder handlers, task bindings, and saved time. It uses temporary data. To capture the rendered popovers during that test in a session that has Screen Recording permission, run `MINUTEBAR_SMOKE_PREVIEWS="$PWD/target" make smoke`.

Data lives in `~/Library/Application Support/MinuteBar/state.json`. It stays on this Mac. Save uses a staged file and atomic replacement under a single-writer lock. A malformed or unsupported state file is surfaced on launch and kept intact. Quit the app before backing up or restoring this file. The first write after upgrading from 0.1 assigns stable IDs to existing tasks and saves the new schema. Existing countdowns and stopwatch sessions stay standalone. If the file is damaged, keep a copy and move it out of the data directory before relaunching with a fresh list.

## Distribution

Local packages are ad-hoc signed. For a universal or Developer ID distribution, install both Rust targets and use the release script:

```sh
rustup target add aarch64-apple-darwin x86_64-apple-darwin
./scripts/package.sh universal
```

For public distribution, set `MINUTEBAR_SIGN_IDENTITY` to your Developer ID Application certificate label and `MINUTEBAR_NOTARY_PROFILE` to an existing `notarytool` keychain profile before packaging. The script signs with the hardened runtime, submits for notarization, and staples the ticket before creating the final ZIP. Run the smoke check and verify the notarized package on the macOS versions and architectures you plan to support.

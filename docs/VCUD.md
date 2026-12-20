# vcud

`vcud` is a per-user macOS daemon; `vcu-mcp` is a stdio MCP adapter. Build with `swift build -c release`. The install helper copies both executables to `~/opt/vcu`, signs them with the existing `vcu Local Signing` identity and bootstraps a GUI launch agent. Run it yourself after reviewing the generated package:

```sh
./scripts/install-vcud.sh
```

The socket is `~/Library/Application Support/vcu/vcu.sock`, with a private parent directory and socket mode 0600. `config.json` supports `allowedApps` (bundle identifiers), `darkButAwake` and `dockOnMain`. Both booleans default to true, including when omitted from an existing config. The default allow-list is Antigravity, Chrome, and System Settings. `KILL` or the `kill` MCP tool disables subsequent actions, releases the sleep assertion, restores saved brightness, and drops the virtual display. Remove `KILL` and restart the LaunchAgent to recover.

## MCP setup

Configure each client to launch `~/opt/vcu/vcu-mcp` with no arguments and no permissions of its own.

Claude Code (`.mcp.json`):

```json
{"mcpServers":{"vcu":{"command":"/Users/YOU/opt/vcu/vcu-mcp","args":[]}}}
```

Codex (`~/.codex/config.toml`):

```toml
[mcp_servers.vcu]
command = "/Users/YOU/opt/vcu/vcu-mcp"
args = []
```

Gemini CLI (`~/.gemini/settings.json`):

```json
{"mcpServers":{"vcu":{"command":"/Users/YOU/opt/vcu/vcu-mcp","args":[]}}}
```

Replace `YOU` with the account's home directory name.

## Safety model and limits

The daemon checks the connecting Unix peer UID and the app bundle ID against the allow-list. Semantic AX operations can run without synthetic keys; posted text and key events require an active unlocked console session. `typeText` and `clearText` re-resolve the ephemeral locator and read back the resulting value. The append-only `audit.jsonl` records method, target/locator metadata, outcome and duration; entered values are omitted and only their character length is recorded. Secure text fields are not read by the AX walker.

The daemon maintains one `CGVirtualDisplay` at 1920×1080 using the Objective-C interface copied exactly in shape from `tools/vdisplay.m`; this interface is private and OS updates may break it. Phase 1 AX locators are intentionally ephemeral. Refresh with `find` after UI changes; a stale handle errors. Antigravity's AX rich editor may ignore `AXValue`, and key delivery remains tied to the app process's focused control. App-directed key and text events go to the target process. Captures require Screen Recording permission and an awake framebuffer.

Dark-but-awake mode defaults on to match the measured configuration: it asserts `PreventUserIdleDisplaySleep`, dims the built-in panel after 120 seconds of HID idle, restores brightness on input, and stops asserting when password screen lock is enabled. The brightness symbols are the ones used by the existing `vcu-dark` experiment. If screen lock is enabled, the daemon refuses to keep the session awake; `wakeForAction` refuses to cross that lock. The display may visibly light during awake work. Keep `KILL` available for immediate action shutdown.

The daemon runs the read-only `sysadminctl -screenLock status` check on one background queue. It starts a refresh after 25 seconds and treats any result aged 30 seconds or more as expired, including across system sleep. A missing, expired, failed or unrecognised reading counts as password lock enabled. Only a single successful off verdict permits the idle display assertion. The two-second deadline applies to the helper process. Timeout cleanup targets only that child. The daemon logs changes in the failure reason without logging the command output. No lock setting is changed.

## Dock on the main display

`status.dock` reports the display ID and whether it is the current main display, for example `{"display":7,"onMain":true}`. vcud uses Accessibility to read the Dock bar’s `AXList` position and size, then maps that frame to a display with `CGGetDisplaysWithRect`. An auto-hidden Dock reports its display while the bar is visible. An empty or fully offscreen frame returns `{"display":null,"onMain":null,"reason":"autohide"}`.

If the Accessibility lookup or display query fails, vcud checks the on-screen window list for a bar-sized Dock window. macOS 26 can expose only full-display Dock windows, which the fallback ignores. If the display is otherwise unknown or ambiguous, both fields are `null` and `reason` is omitted. Detection also works with `dockOnMain` disabled.

With `dockOnMain` enabled, vcud checks at startup, after creating the agent display, and periodically while idle. The socket and MCP method `dockHome {}` requests the same check. Every trigger requires 120 seconds of HID idle, an unlocked console session, Post Events permission, and a Dock bar located on the agent display. These checks also apply when dark-but-awake mode is off.

To summon a bottom Dock, vcud briefly moves the pointer to the bottom centre of the main display and posts downward mouse movement to the session for about 0.6 seconds. It checks the Dock location again before restoring the pointer. If the user resumes input or the session locks, vcud stops moving the pointer. Each attempt is audited and starts a five-minute cooldown shared by all triggers, including across daemon restarts.

`dockHome` returns a `status` string. `moved` means the Dock was observed on the main display after the gesture. `unconfirmed` means the gesture finished without that observation. `interrupted` means a safety check stopped the operation. A skipped request reports `disabled`, `active`, `rateLimited`, `unknown`, `alreadyHome` or `otherDisplay`. Input permission and cursor failures return RPC errors.

No multi-agent scheduler, AX observer shadow tree, structured adapters, or guarantee of unattended operation is included in Phase 1. Grant Accessibility, Screen Recording, and Post Events to the signed `vcud` launch agent as needed; MCP clients do not need those grants.

## Phase 2 socket and MCP interface

Send one UTF-8 JSON-RPC 2.0 object per line. A successful response carries
`result`. A failure carries `error.message`. The socket and MCP adapter use
the same method names and parameters. `status.supportsPressKey` advertises Phase 2.

- `find {app, role, label?, identifier?, domClass?, nth?}` combines the filters.
  Role and identifiers (AX or DOM) match exactly. The label is a case-insensitive
  substring and domClass matches a whole class token. The default nth is zero.
- `snapshot {app, under?, maxDepth?, maxNodes?, roles?}` returns nodes in
  breadth-first order. The root has depth zero and parent -1. Parent indices
  refer to the traversal before role filtering. An app-owned handle in under
  selects a subtree. The node budget defaults to 200 and caps at 1000.
- Both methods return a handle, role, label and frame. Available AX metadata
  includes roleDescription, subrole, identifier, domIdentifier, domClassList,
  enabled, focused, hidden and minimized. The label uses the first nonblank title, description,
  string value (up to 200 characters), placeholder, help, related title, AX
  identifier or DOM identifier. Unlabelled buttons and containers can combine
  up to three static text labels within three levels of the traversed tree.
  Secure fields omit the value. Handles expire as the UI changes or the bounded
  handle cache fills.
- `pressKey {"app":"com.google.antigravity","key":"a","modifiers":["cmd"],"repeat":1}`
  posts down/up pairs to the process. Supported names are return, enter, escape,
  tab, space, delete, forwardDelete, up, down, left, right, home, end, pageUp,
  pageDown and a–z. Modifiers are cmd, shift, option and control. Repeat accepts
  1–20 and defaults to 1. Each pair requires an unlocked console and Post Events
  permission. An optional handle requires that control to retain focus. The audit
  records the operation and app and omits the key.
- `readValue {app, handle}` keeps string values intact. For `AXCheckBox` controls,
  including macOS switches, numeric zero and one are returned as `"0"` and `"1"`.
  A missing or mixed numeric value returns an empty string. Treat that as unknown.
  The action guard below continues to compare strings only.
- `press {app, handle, ifValue?: {handle, equals}}` can guard a press on the
  full string value of a second element in the same app. The daemon checks
  exact UTF-8 equality immediately before AXPress. The app processes the AX
  read and press separately.

## Save panels (`saveDialog`)

`saveDialog {app, directory, filename, overwrite?, createDirectory?, waitForFile?, extension?, convert?}`
answers the host app's open Save panel, for example the one Chrome shows for a download when it asks where
to save. Since macOS 14 the panel runs in a per-host XPC service. The daemon reads and sets the panel through
the host's AX tree, inside the window with identifier `save-panel`. It sends the Go to Folder keys to the
service's pid. Any other method reaches that service with `app: "panel:<host bundle id>"`.

Steps: cancel any confirmation sheet left over from an earlier attempt, go to `directory`, check the Where
popup, set the name, press Save, then answer the sheets Save raises:

- **Extension sheet**: `AXSheet` with identifier `AlternateExtensionAlert`. The panel raises it when the typed
  extension is not the one the panel was opened for, for example a `.png` name on a JPEG download. Its message
  reads "You have used the extension “.png” at the end of the name. The standard extension is “.jpg”." Its
  buttons are `action-button-1` "Use .png", `action-button-2` "Use .jpg" and `action-button-3` "Cancel".
  `extension: "keep"` (the default) chooses the typed extension. `extension: "native"` chooses the standard
  one, so `x.png` is saved as `x.jpg`. The daemon picks the button by the extension its label names, and falls
  back to the identifiers only for `keep`.
- **Replace sheet**: pressed only with `overwrite`. Otherwise the call fails.
- **Any other sheet**: the call fails and reports the sheet's text.

If anything fails after a panel is found, the daemon dismisses the sheets and presses the panel's Cancel, which
also cancels the download. The error message ends with "Save panel cancelled". Chrome allows one Save panel per
window, so a forgotten panel would block every later download in that window. A sheet is cancelled by its
AXCancelButton, a button labelled Cancel (or the extension sheet's `action-button-3`), else Escape; never by
position, since the last button of a Replace sheet replaces. A failure after the panel closed (waiting for the
file, convert) ends with "Save panel already closed": the file may be on disk.

A name without an extension gets the panel's standard extension appended without a sheet (`report` is saved as
`report.jpg`). With `waitForFile`, `name` and `path` then report the file that was written.

The result holds `status`, `path` and `name` (the final name, after an extension choice), plus `replaced` and
`extensionSheet` (`{policy, chosen, chosenExtension, standardExtension}`, or null when no sheet appeared).
With `waitForFile` (seconds), the daemon waits until the file has a new inode or modification time and no
`<name>.crdownload` remains. It then adds `exists`, `bytes`, `format` (sniffed from the first bytes: png,
jpeg, gif, webp, heic, avif, tiff, bmp, pdf) and `formatMatchesName`. When the format does not match the
name, the result carries a `warning`: "name/format mismatch: x.png holds JPEG data".

`convert: "png"` (also jpeg, tiff, heic, bmp, gif) rewrites the saved file into that format with `sips`. It
applies only when the final name has that format's extension and the bytes are another format. It writes a
temporary file and replaces the original atomically, then reports `convertedFrom`. It needs `waitForFile`.

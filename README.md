# vcu

Computer use for macOS agents, built on the Accessibility API instead of screenshots and pointer clicks.

- `vcud` is a per-user launchd daemon that holds the macOS privacy grants (Accessibility, Screen Recording, Post Events). It finds and presses controls, types text, answers native Save panels and keeps an audit log, for an allow-list of apps, without moving the user's pointer. See [docs/VCUD.md](docs/VCUD.md).
- `vcu-mcp` is a thin stdio MCP server that forwards agent tool calls to `vcud` over a local socket.
- `vcu-probe` is the measurement tool the design is based on (below). Design notes are in [docs/ENGINE-DESIGN.md](docs/ENGINE-DESIGN.md).

Install (macOS 15+, Swift toolchain, a self-signed code-signing identity named `vcu Local Signing` in your keychain): `swift build -c release && scripts/install-vcud.sh`. Set `VCU_LABEL` to choose the launchd label / signing identifier (default `com.kucats.vcud`) and keep it the same across reinstalls, otherwise macOS asks for the privacy grants again. Review the script before you run it: it signs and loads a daemon that can control other apps.

The virtual display uses the private `CGVirtualDisplay` interface, which Apple does not document and may change. Licensed under GPL-3.0 (see LICENSE).

## vcu-probe

A local Swift 6 command-line probe for a macOS GUI login session. Build with `swift build -c release`. The executable is `.build/release/vcu-probe`. Each invocation prints one JSON object with permission preflights and elapsed wall-clock milliseconds. Matrix reports individual failures in its rows.

## Permissions

Run from the logged-in user's Terminal. Open System Settings → Privacy & Security → Accessibility and enable the responsible executable or terminal host. In Screen & System Audio Recording (Screen Recording on older versions), grant screen access to the same responsible app. Use the add button and Command-Shift-G to locate the release executable if needed. Quit and reopen the host after changing permissions, then check the permission fields in `lockstate`. A rebuilt or relocated executable can require a fresh grant. The probe checks permissions without requesting a prompt.

## Commands

Use a running app's display name, bundle ID or absolute bundle path for APP. The probe never launches the target.

```text
vcu-probe apps
vcu-probe windows APP
vcu-probe capture WINDOW_ID out.png
vcu-probe ax PID [MAX_DEPTH]
vcu-probe press PID INDEX
vcu-probe setvalue PID INDEX TEXT
vcu-probe focus PID INDEX
vcu-probe key PID KEYNAME [--tap]
vcu-probe type PID TEXT [--tap]
vcu-probe click PID GLOBAL_X GLOBAL_Y [--tap]
vcu-probe lockstate
vcu-probe matrix APP
```

Read the indented tree with `vcu-probe ax PID | jq -r '.result.tree'` (replace PID with the decimal process ID). Indices start at zero and follow breadth-first order. Parent indices identify branches. The default depth is six. A fresh traversal resolves every action, so a changing UI can reuse an index. Inspect the tree immediately before acting. Traversals have a 4,096-node limit and check a ten-second soft deadline between nodes.

Named keys are return, enter, escape, tab, space, delete and the four arrow directions. Use type for Unicode text. Clicks use global Quartz coordinates in points, with the origin at the main display's upper left. PID mode posts a down/up pair without a cursor warp. A process may ignore it or route it to another window. The optional session tap requires the target to be frontmost and uses normal session routing. It can affect the user's cursor or focus. Input commands require an active console session reported as unlocked. Posting success only means the events were submitted.

## Measuring the lock transition

Start Antigravity and grant permissions in the GUI session. Run the following from that session's terminal. Lock the Mac during the delay, leave it locked until the second command finishes, then unlock and compare the JSON files. Keep local output outside the repository.

```sh
.build/release/vcu-probe matrix /Applications/Antigravity.app > "$TMPDIR/vcu-before.json"
(sleep 20 && .build/release/vcu-probe matrix /Applications/Antigravity.app > "$TMPDIR/vcu-during.json") &
```

Matrix reads CG window metadata, selects the AX main window by unique title when possible, and reports its selection method. It requests a single ScreenCaptureKit image in memory and inspects a depth-six AX tree. No screenshot or tree text is written. Image dimensions establish buffer availability only. Protected or blank pixels and accessibility trees with little content can still produce successful API calls.

The public Core Graphics session dictionary exposes console membership. The observed string key `CGSSessionScreenIsLocked` has no public SDK constant or stability guarantee. An absent lock key in an on-console dictionary is interpreted as unlocked. A missing dictionary means unknown. The IOKit IODisplayWrangler power-state heuristic treats states below 4 as asleep when available. Core Graphics reports the main display separately. Neither sleep signal establishes the lock state.

The release target is macOS 15 or newer. Apple's SDK marks CGWindowListCreateImage unavailable for this target. [ScreenCaptureKit screenshot API](https://developer.apple.com/documentation/screencapturekit/scscreenshotmanager) · [Core Graphics PID posting](https://developer.apple.com/documentation/coregraphics/cgevent/posttopid(_:))

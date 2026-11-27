# vcud Phase 1

`vcud` is a per-user macOS daemon; `vcu-mcp` is a stdio MCP adapter. Build with `swift build -c release`. The install helper copies both executables to `~/opt/vcu`, signs them with the existing `vcu Local Signing` identity and bootstraps a GUI launch agent. Run it yourself after reviewing the generated package:

```sh
./scripts/install-vcud.sh
```

The socket is `~/Library/Application Support/vcu/vcu.sock`, with a private parent directory and socket mode 0600. `config.json` supports `allowedApps` (bundle identifiers) and `darkButAwake` (defaults true). The default allow-list is Antigravity, Chrome, and System Settings. `KILL` or the `kill` MCP tool disables subsequent actions, releases the sleep assertion, restores saved brightness, and drops the virtual display. Remove `KILL` and restart the LaunchAgent to recover.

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

The daemon maintains one `CGVirtualDisplay` at 1920×1080 using the Objective-C interface copied exactly in shape from `tools/vdisplay.m`; this interface is private and OS updates may break it. Phase 1 AX locators are intentionally ephemeral. Refresh with `find` after UI changes; a stale handle errors. Antigravity's AX rich editor may ignore `AXValue`, and key delivery remains tied to the app process's focused control. Synthetic input is process-scoped, not window-scoped. Captures require Screen Recording permission and an awake framebuffer.

Dark-but-awake mode defaults on to match the measured configuration: it asserts `PreventUserIdleDisplaySleep`, dims the built-in panel after 120 seconds of HID idle, restores brightness on input, and stops asserting when password screen lock is enabled. The brightness symbols are the ones used by the existing `vcu-dark` experiment. If screen lock is enabled, the daemon refuses to keep the session awake; `wakeForAction` refuses to cross that lock. The display may visibly light during awake work. Keep `KILL` available for immediate action shutdown.

No multi-agent scheduler, AX observer shadow tree, structured adapters, or guarantee of unattended operation is included in Phase 1. Grant Accessibility, Screen Recording, and Post Events to the signed `vcud` launch agent as needed; MCP clients do not need those grants.

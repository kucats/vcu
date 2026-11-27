# Probe results

Recorded 2026-11-27T22:47:33+09:00 on arm64 macOS 26.6.2 using the release binary in the managed command environment. Lock state and display sleep were unknown. The process saw zero running apps, and both TCC preflights returned false. App resolution failed before any of the three matrix operations could run. This run provides no evidence about locked-session capability.

## `vcu-probe apps`

```json
{
  "command": "apps",
  "elapsedMs": 5.488167,
  "permissions": {
    "accessibility": false,
    "postEvents": false,
    "screenRecording": false
  },
  "result": {
    "apps": []
  }
}
```

## `vcu-probe lockstate`

```json
{
  "command": "lockstate",
  "elapsedMs": 10.310667,
  "permissions": {
    "accessibility": false,
    "postEvents": false,
    "screenRecording": false
  },
  "result": {
    "dictionaryAvailable": false,
    "displayAsleepIOKit": null,
    "ioDisplayWranglerPowerState": null,
    "locked": null,
    "lockKeyPresent": false,
    "mainDisplayAsleepCG": null,
    "onConsole": null
  }
}
```

## `vcu-probe matrix /Applications/Antigravity.app`

```json
{
  "command": "matrix",
  "elapsedMs": 8.37225,
  "permissions": {
    "accessibility": false,
    "postEvents": false,
    "screenRecording": false
  },
  "result": {
    "capabilities": [
      {
        "error": "No matching running application",
        "ms": 0.473083,
        "probe": "resolve",
        "status": "error"
      },
      {
        "ms": 0,
        "probe": "windows",
        "reason": "No resolved PID",
        "status": "skipped"
      },
      {
        "ms": 0,
        "probe": "capture",
        "reason": "No resolved PID",
        "status": "skipped"
      },
      {
        "ms": 0,
        "probe": "ax",
        "reason": "No resolved PID",
        "status": "skipped"
      }
    ],
    "sessionAfter": {
      "dictionaryAvailable": false,
      "displayAsleepIOKit": null,
      "ioDisplayWranglerPowerState": null,
      "locked": null,
      "lockKeyPresent": false,
      "mainDisplayAsleepCG": null,
      "onConsole": null
    },
    "sessionBefore": {
      "dictionaryAvailable": false,
      "displayAsleepIOKit": null,
      "ioDisplayWranglerPowerState": null,
      "locked": null,
      "lockKeyPresent": false,
      "mainDisplayAsleepCG": null,
      "onConsole": null
    }
  }
}
```

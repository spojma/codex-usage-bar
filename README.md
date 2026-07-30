# Codex Usage Bar for macOS

A native menu bar indicator that shows usage across all Codex limits available
to the current account. The menu bar displays the percentage used from the
primary 7-day allowance. Click it to open a compact panel with every available
limit, usage progress, and reset time.

## Features

- Automatically discovers all buckets exposed by the local `codex app-server`.
- Supports 5-hour, daily, weekly, monthly, model-specific, and new limit types.
- Fills each progress bar from left to right as usage increases.
- Uses a green-to-yellow-to-red usage gradient.
- Refreshes on launch, every 5 minutes, after the Mac wakes, and when opened.
- Starts automatically when you sign in to macOS.
- Installs `Codex Usage Bar.app` for launching from Spotlight or Launchpad.

## Privacy

- Usage data is read only through the local `codex app-server`.
- The app never reads `auth.json`.
- The app does not read or store task prompts or chat content.
- Accessibility is used only to identify the currently selected model.
- The app makes no direct requests to Claude, Anthropic, or third-party services.

## Requirements

- macOS 13 or later.
- Xcode Command Line Tools.
- Python 3.
- An installed and authenticated Codex CLI or Codex app.

If the Swift compiler is unavailable, install the command-line tools:

```bash
xcode-select --install
```

## Installation

1. Download and extract the repository or release archive.
2. Open Terminal in the extracted folder.
3. Run:

```bash
bash Install.command
```

The installer:

- builds the native Swift/AppKit interface;
- copies the runtime to
  `~/Library/Application Support/CodexUsageBar`;
- creates the `com.local.codex-usage-bar` LaunchAgent;
- creates `~/Applications/Codex Usage Bar.app`.

## Controls

- Click the menu bar indicator to open or close the panel.
- Click the circular arrow to refresh immediately.
- Click the power button to quit the menu bar app.
- After quitting, open `Codex Usage Bar` from Spotlight to start it again.

macOS may request Accessibility permission for `osascript` or Python so the app
can identify the model selected in the active Codex window. This permission is
not required for reading the numerical usage limits.

## Diagnostics

Print every available limit:

```bash
python3 "$HOME/Library/Application Support/CodexUsageBar/agent_limits.py"
```

Error log:

```text
~/Library/Application Support/CodexUsageBar/logs/stderr.log
```

## Uninstallation

Run the following command from the extracted project folder:

```bash
bash Uninstall.command
```

This removes the LaunchAgent, menu bar runtime, logs, and the launcher app from
`~/Applications`.

# Relay

Drag a local chat to your Mac’s notch and continue it in Codex, Claude Code, T3 Code or Conductor.

## Install on macOS

**With an agent** · Give a Mac agent with access to this repository the following prompt. The [agent install guide](agent-install.md) covers download verification, optional permissions and a first-use check.

> Install Relay on my Mac from https://github.com/butter-computer/relay. Follow `agent-install.md`, explain any macOS prompts before I approve them, and verify the menu bar app opens. Let me choose a test chat.

**By hand** · On macOS 14 or later, download the universal DMG from [GitHub Releases](https://github.com/butter-computer/relay/releases/latest). Open it, drag **Relay** to **Applications**, eject the image and open Relay from Applications. Look for the two arrows in the menu bar. If GitHub shows a 404, sign in with an account that has access to this repo.

- **First launch** — Relay is ad hoc signed and hasn’t been notarized by Apple. If macOS can’t verify the developer, review [Apple’s guidance](https://support.apple.com/en-us/102445) before deciding whether to open it.
- **Sidebar drags** — Optional [Accessibility access](https://support.apple.com/guide/mac-help/allow-accessibility-apps-to-access-your-mac-mh43185/mac) lets Relay identify the row you drag. This permission is broad. You can skip it and use the menu bar to search or paste a local chat link.
- **Privacy** — Relay copies text locally and never submits a prompt. The destination app may sync or process its copy under its own settings.

<img src="Screenshots/destinations.png" alt="Relay’s Copy to picker after dropping a Codex chat" width="438">

The steps below describe 1.7.6. Check the release notes for the version you download. Relay 1.5 supports Codex and Claude Code and starts copying as soon as it matches a chat.

## How to use Relay 1.7.6

1. Drag a chat title from Codex, Claude, T3 Code or Conductor to the top center of the screen. Relay ignores drags from other apps. In Conductor, drag a chat tab or drag the workspace row to copy its active chat.
2. Release over the notch. Pick one of the other installed apps in **Copy to**. Closing the picker cancels the transfer.
3. Wait for the checkmark and use **Open**. For Conductor, Relay automatically uses the only ready local workspace, even if the chat came from another project. With multiple workspaces, Relay uses a unique folder or repository match and asks you to choose only when it can’t tell which one to use.

You can also click Relay’s arrows in the menu bar, search your local chats, paste a local chat link or paste a transcript with ⌘V. Right-click the arrows to quit. Quit older copies before launching a new build.

To match internal drags, enable **Match sidebar titles** in Relay and grant the installed copy access under **System Settings → Privacy & Security → Accessibility**. Some macOS versions call this **System & App Protection Override**. macOS may require a fresh grant after a locally signed update. Relay uses a session ID when available. To distinguish repeated titles, it checks the visible project heading in Codex and Claude Code, the project on the row or heading in T3 Code, and the workspace for Conductor tabs. If the match is still ambiguous, paste a session link or pick the chat manually.

## How the copy works

| App | What Relay creates |
| --- | --- |
| Codex | A local thread through the app’s Codex CLI importer. Install zstd to read compressed rollouts. |
| Claude Code | A new local transcript that opens in Claude Desktop’s Code tab. You can also use `/resume`. |
| T3 Code | A local Claude Agent thread in the original project. Relay adds the project to T3 if needed. The Open button targets the new thread. |
| Conductor | A new Claude chat tab in an existing local workspace. If Conductor is already open, save your work and choose **Restart & Open Conductor** to refresh its cached tabs. You can also relaunch it yourself and select the new tab. |

Relay copies user and assistant text. The original remains in place. Project files, attachments, tool permissions and hidden reasoning stay out of the transfer. Selected text and exported files may contain private information. Each copy is independent. Relay never submits a prompt. Continuing a session requires a working provider login in the destination app.

Relay reads the source catalog in read-only mode. For T3 Code 0.1.16 and Conductor 0.81.0, Relay writes new records directly into the destination’s local SQLite store and creates a backing Claude Code JSONL transcript under `~/.claude/projects`. That transcript can also appear in Claude Code. These integrations depend on internal formats. Relay checks the migration version (135 for T3, 121 for Conductor) before importing and rolls back failed writes. Open the destination once to initialize its database. Cloud-only history is unavailable.

## Build and test

The development build targets Apple silicon, macOS 14 or later, with Swift command line tools.

```sh
./build.sh
open build/Relay.app
./test.sh --integration
Tests/native.sh
```

Use `./test.sh --headless --integration` to skip live WindowServer hit testing. The native matrix test requires the two supported local database schemas and the Codex CLI. It creates temporary stores from table definitions, checks all twelve transfer directions using synthetic messages, forces partial failures and verifies rollback and SQLite integrity.

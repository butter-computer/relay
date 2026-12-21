# Relay

Relay lets you copy local chats between Codex and Claude Code by dragging them to your Mac’s notch.

## Install on macOS

**With an agent** · Give a Mac agent with access to this repository the following prompt. The [agent install guide](agent-install.md) covers download verification, optional permissions and a first-use check.

> Install Relay on my Mac from https://github.com/butter-computer/relay. Follow `agent-install.md`, explain any macOS prompts before I approve them, and verify the menu bar app opens. Let me choose a test chat.

**By hand** · On macOS 14 or later, download the universal DMG from [GitHub Releases](https://github.com/butter-computer/relay/releases/latest). Open it, drag **Relay** to **Applications**, eject the image and open Relay from Applications. Look for the two arrows in the menu bar. If GitHub shows a 404, sign in with an account that has access to this repo.

- **First launch** — Relay is ad hoc signed and hasn’t been notarized by Apple. If macOS can’t verify the developer, review [Apple’s guidance](https://support.apple.com/en-us/102445) before deciding whether to open it.
- **Sidebar drags** — Optional [Accessibility access](https://support.apple.com/guide/mac-help/allow-accessibility-apps-to-access-your-mac-mh43185/mac) lets Relay identify the row you drag. This permission is broad. You can skip it and use the menu bar to search or paste a local chat link.
- **Privacy** — Relay copies text locally and never submits a prompt. The destination app may sync or process its copy under its own settings.

<img src="Screenshots/drop.png" alt="Relay expands under the notch to accept a conversation" width="540">

[Watch the notch animation with a sample conversation](Screenshots/Relay-motion.mp4)

## Use

Relay lives in the macOS menu bar. Each copy creates an independent session. Later messages don’t sync between apps.

* Drag a chat toward the top center of your display. Release over the panel to copy a matched chat immediately. Internal sidebar drags can also land on the physical notch. The display’s Reduce Motion setting disables the spring and pointer effects. A local chat URL, session ID, unique title, or indexed session file can identify the conversation.
* In Claude Desktop’s **Code** tab, start on the session title in the sidebar. Relay uses that row’s link to look up the local Claude Code transcript, even when another split pane is active. A nested session’s parent name is ignored. With no link, a unique title can still match. A chat visible only in the cloud has no local transcript to copy.
* Click the two arrows in the menu bar to search recent chats by title or project. Selecting a chat or pasting a matching link with ⌘V starts the copy. Cloud-only chats and public share links without a local ID aren't supported.
* For internal sidebar drags, enable Relay in **System Settings → Privacy & Security → Accessibility**. Some macOS versions call this **System & App Protection Override**. A locally signed update may require approval again. Relay looks up the original row at mouse-down in Codex or Claude, before the drag can move or hide the title. The lookup checks across the same row when the pointer lands on padding. Turn this off with **Options → Match sidebar titles**. Native chat links still work without permission. If the title is ambiguous or the app hides the row, paste the chat link or pick the session in Relay.
* Relay shows **Copying to Claude…** or **Copying to Codex…**, then a green checkmark and **Done**. Use **Open in Claude** or **Open in Codex** when ready. The destination app only opens on request. The original project folder is reused for future turns. If it is missing, you can choose a replacement. Files in the project aren't copied.
* Right-click the menu bar icon to quit. To start Relay automatically, add the installed app to Login Items in System Settings.

## Data and compatibility

Relay reads the local Codex thread index and available JSONL or zstd rollouts, plus Claude Code project logs and Claude Desktop's local session metadata. It filters for user and assistant text. It skips tool events, hidden reasoning blocks, attachments, and system and developer messages. Visible text can still include secrets, code, progress updates or instructions. Only drop or select conversations you intend to share with the other app. Very large chats may exceed the destination's context window.

Claude imports are new, owner-readable/writable JSONL transcripts under the user's Claude Code projects directory. The Open button launches the new ID directly in Claude Desktop through its claude://resume?session= link. This does not require a separate terminal login. The new session uses a recent Claude Desktop model when available. If the desktop handoff fails, use /resume in the Code tab. This relies on Claude Code's local file format and does not import into the ordinary Claude web chat.

For Codex, Relay stages only the selected message text in a temporary directory, runs the Codex app-server session importer with an isolated HOME and the regular CODEX_HOME, then keeps the new thread ID for the Open button. The staging directory is removed on return. The importer and local schemas are version-dependent. Neither path starts an inference turn. Destination apps may sync or process data according to their own settings.

## Build and check

Apple silicon, macOS 14 or newer, Swift command line tools. Install the desktop apps and the Codex CLI. Claude Desktop handles the resume link directly. Relay prefers the bundled Codex executable. Homebrew zstd is needed for compressed rollouts.

```sh
./build.sh
open build/Relay.app
./test.sh
./test.sh --integration
```

The Codex sidebar regression test opens a temporary AppKit list with two synthetic Codex sessions. It exercises accessibility hit-testing, the drop handler and the resulting copies from the label, both row margins and a row hidden during the drag. Run it alone with `Tests/rows.sh`. It needs a graphical macOS session.

The Claude sidebar test exercises duplicate titles, adjacent split panes, nested sessions, menu buttons and margins. The integration check follows a simulated Claude row drop through the real Codex importer and checks the saved messages in a temporary Codex home. Run `./test.sh --headless --integration` to skip WindowServer hit testing when the screen is locked. The optional --catalog flag reads local session counts and parses sample sessions without printing message text. Tests do not launch the destination desktop apps. Screenshots in this folder use made-up chats.

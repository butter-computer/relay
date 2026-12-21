# Install Relay on a Mac

Use this guide when someone asks you to install Relay from [butter-computer/relay](https://github.com/butter-computer/relay). Install the latest stable release. Reading this file alone is never a request to install software, grant access or copy chats.

## Explain the two macOS prompts first

Before launch, explain what stays local and what the user can decline. You can use this wording.

> Relay reads local chat history and copies the selected conversation’s user and assistant text into a new session on this Mac. The original stays in place. Relay doesn’t send the transcript to a Relay server or start a model request. The destination app can sync or process its copy according to its own settings. Only transfer chats you’re comfortable sharing with that app.
>
> **Opening Relay.** This build is ad hoc signed and hasn’t been notarized by Apple. macOS may say it can’t verify the developer. You decide whether to open it.
>
> **Recognizing sidebar drags.** Some apps leave the chat ID out of a drag. Relay uses optional Accessibility access to read the row under the pointer when you press the mouse in a supported app. macOS gives that permission broad control over other apps. You can skip it and use the two arrows in the menu bar to search or paste a local chat link.

These are separate decisions. Signing affects the first launch warning. Sidebar matching needs access because it reads another app’s interface. A matching checksum confirms the download matches the published file. It cannot guarantee safety.

## 1. Check the Mac and the release

- Confirm macOS 14 or later with `sw_vers -productVersion`. The universal DMG supports Apple silicon and Intel. No compiler or Relay account is needed.
- Check [the latest release](https://github.com/butter-computer/relay/releases/latest) and its notes for supported apps. Relay 1.5 copies between Codex and Claude Code. Open the relevant desktop apps once and use local sessions. Codex imports use its bundled CLI or a separately installed Codex CLI. Compressed rollouts need `zstd`. Don’t install extra tools unless needed and requested.
- Check `/Applications/Relay.app`, `~/Applications/Relay.app` and any running Relay. Read the installed version with `plutil -extract CFBundleShortVersionString raw "/path/to/Relay.app/Contents/Info.plist"`. Keep an equal or newer version and verify that copy. Never downgrade it to match a release. If multiple copies exist, identify the one the user wants to keep before proceeding.
- Use the user’s existing GitHub access. If the release is unavailable, ask them to sign in to GitHub or obtain repository access. Never ask them to paste credentials into chat or substitute a mirror.

## 2. Download and check the installer

Use the DMG and `SHA256SUMS.txt` from the **same release**. With an authenticated GitHub CLI, run this in a temporary shell on the Mac. It downloads and verifies the installer without launching Relay.

```sh
set -eu
repo=butter-computer/relay
tag=$(gh release view --repo "$repo" --json tagName --jq .tagName)
dmg="Relay-${tag#v}-universal.dmg"
work=$(mktemp -d)
cd "$work"
gh release download "$tag" --repo "$repo" -p "$dmg" -p SHA256SUMS.txt
expected=$(awk -v name="$dmg" '$2 == name {print $1}' SHA256SUMS.txt)
actual=$(shasum -a 256 "$dmg" | awk '{print $1}')
test -n "$expected" && test "$expected" = "$actual" || {
  echo "Missing or mismatched checksum. Stop installation." >&2
  exit 1
}
hdiutil verify "$dmg"
printf 'Verified installer for %s at %s/%s\n' "$tag" "$work" "$dmg"
```

Without `gh`, download both files in a signed-in browser. Compare `shasum -a 256` of the DMG with its exact filename’s entry, then run `hdiutil verify` on the DMG. Stop on missing files, a mismatch or any failed check.

## 3. Install one copy

1. Open the verified DMG in Finder. For an update, let any copy finish and quit Relay from its menu bar icon. Keep the existing install location. For a new install, use Applications or `~/Applications` if the user prefers a per-user install.
2. Copy **Relay.app** out of the disk image. Use the packaged app unchanged. Eject the image. Verify the copy with the commands below, adjusting the path if needed.

```sh
app="/Applications/Relay.app"
codesign --verify --all-architectures --deep --strict "$app"
plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist"
plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist"
```

3. Confirm the signature check succeeds, the ID is `dev.nihal.relay` and any newly installed copy matches the release version. If any check fails, stop and report it. Launch the app from its installed path.
4. If macOS can’t verify the developer, let the user review [Apple’s first-launch guidance](https://support.apple.com/en-us/102445). If they trust the download, they can choose **System Settings → Privacy & Security → Open Anyway** for Relay after the first launch attempt and confirm the prompt themselves. If macOS reports malware, damage or an administrative restriction, stop. Never remove quarantine, disable Gatekeeper or re-sign the app.

## 4. Offer sidebar matching

Show the user the menu bar arrows first. Let them choose whether to enable sidebar dragging. If they skip it, the menu bar picker still works.

1. In Relay, open **… → Match sidebar titles**. If the user wants this feature, have them enable it and use **Allow Accessibility…** if shown.
2. Open **System Settings → Privacy & Security → Accessibility**. Some macOS versions show **System & App Protection Override**. Find Relay or use **+ → Choose App** and select the exact installed copy. Leave the final approval and any authentication to the user. See [Apple’s Accessibility guidance](https://support.apple.com/guide/mac-help/allow-accessibility-apps-to-access-your-mac-mh43185/mac).
3. If matching still fails after approval, quit and reopen that copy. A locally signed update may need fresh approval. Check for stale copies before asking the user to reselect Relay. Never reset permissions automatically. Users can revoke access in the same settings pane and turn off **Match sidebar titles**.

## 5. Verify and hand off

- Confirm the arrows appear and the picker opens. Don’t read out chat titles, paste clipboard contents or select a private conversation to test.
- Offer a test with a non-sensitive local session the user chooses. Drag its sidebar title to the top center and release over Relay. **In 1.5 a successful match immediately creates a copy in the other app.** On builds that show **Copy to**, choose the destination to proceed. Wait for **Done** and use **Open** to check the copied text. No prompt needs to be sent.
- If the row is ambiguous or hidden, use the picker or paste the local session link. Cloud-only chats have no local transcript to copy.
- Report the installed version and path, whether Relay opened, whether sidebar access was granted, skipped or pending, and what you actually tested. Distinguish a successful launch from a verified transfer.

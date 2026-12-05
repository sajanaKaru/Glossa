# Glossa v1.2.2 — Security Hardening

## [1.2.2] - 2026-12-05

### Security
- **Hardened runtime**: the app is signed with the hardened runtime, which blocks library injection through `DYLD_INSERT_LIBRARIES`.
- **Auto-replace checks its target**: the frontmost app, focused element and selected text are re-checked right before replacing. If anything changed, nothing is replaced. The result is then copied to the clipboard only if nothing else was copied while the request ran; otherwise your newer copy is kept, the result is not saved anywhere, and a message says it was not copied.
- **No partial replacements**: a polish reply is used only if the provider reports a clean finish. Control characters are removed from it.
- **No more key import**: Glossa no longer reads another app's API key store. If you never entered a Groq key yourself, clear it in Settings and add your own.
- **Simulated copy**: password fields are skipped. Glossa does not restore or overwrite your clipboard afterwards (see "Shortcut without a click"): the copied text stays on it. See "Shortcut without a click" under Changed for when copied text is sent.
- **Network and errors**: no disk cache or cookies, no cross-origin redirects, and fixed error messages in place of raw provider text.
- **API keys**: format is checked before a key is sent anywhere. Keys are saved as non-synchronizable; the this-device-only class is requested but has no effect until the app has a Developer ID signature.
- **Release script**: refuses to overwrite a published version unless `--overwrite-published` is given.

### Fixed
- **Auto-replace in Safari text areas and VS Code**: these apps can report a successful write and ignore it. Glossa now reads the text back and falls back to pasting, and tells you if it still cannot confirm the change. The result is then on the clipboard, unless you copied something else while the request ran: in that case Glossa does not paste or copy, and the result is not saved anywhere.
- **Clear Key**: a Groq key saved after Clear Key is read again. If a Groq key you saved earlier still shows as not configured, save it once more.
- **Clear Key after an update**: keys saved by an earlier build can now be cleared (macOS error -25244). macOS does not let the new build delete the entry itself, so Glossa overwrites the key with a blank; Settings says so, and you can delete the empty entry in Keychain Access. If a key cannot be removed, Settings now says that and keeps the message on screen.

- **Groq works again**: Groq shut down both models Glossa used. They are replaced by `openai/gpt-oss-120b` (default) and `openai/gpt-oss-20b`; a saved old selection moves to the default.
- **Test Connection checks the model**: it now sends a very small request to the selected model, so an unavailable model is reported. Changing the model requires a new test before saving.

- **Gemini models**: retired models are removed from the picker. It now offers `gemini-3.5-flash-lite` (default), `gemini-3.6-flash`, `gemini-3.8-flash` and `gemini-3.1-flash-lite`; a saved retired selection moves to the default.
- **`gemini-3.8-flash`**: gets more time and room to answer. If it still times out or hits the length limit, Glossa says so and suggests another choice. It can be slow.
- **Gemini errors**: the provider's error code (such as `RESOURCE_EXHAUSTED`) is shown and logged, and quota errors are explained.
- **Password managers**: when the clipboard held an entry marked concealed or temporary, Glossa no longer writes it back after copying or pasting, so it cannot outlive the manager's auto-clear. This includes entries that declare the marker without any data. The clipboard is left empty. An entry that is not marked is restored like any other.
- **Settings**: reopening the window no longer shows messages from the last time.

### Expected after upgrading
- The first time Glossa uses a stored key, macOS may ask: "Glossa wants to access key com.glossa.macos.apikey" and request your login password. The new build has a different ad-hoc signature, so this happens once per upgrade (for each saved key) and is not a fault. Choose **Always Allow**.

### Known limitation
- **Accepted risk (rated HIGH in review; owner decision, 5 Dec 2026): polish can erase data on your clipboard.** When Glossa reads the selection through Accessibility, your clipboard still holds whatever you copied earlier. The popover polish copies its result over it automatically and does not put it back. Auto-replace leaves the clipboard alone when the direct write works; its fallbacks (read-only or changed target, unconfirmed write) put the result over your earlier data. The paste fallback writes the result to the clipboard, presses ⌘V and puts the earlier contents back only if it sees the text change and nothing else has written; otherwise they are gone. Password-manager entries are never put back, and other special data may not come back in full. The only guard skips these writes if the clipboard changed after the request began. Checking and then writing or restoring is not one step, so data copied in between can be overwritten too.
- The app is still ad-hoc signed with an identifier-only requirement, so another local program could sign itself with the same identifier. Closing this needs a Developer ID certificate and notarization.

### Changed
- **Shortcut without a click**: in apps that do not expose the selection through Accessibility, translate and polish start right away, with no extra click, when the simulated copy gives one fresh result while the front app, the focused field and the selection match when checked just before ⌘C, when the clipboard is first seen to change and again just before the text is used, and no focus or front-app change event arrived in between. Glossa waits for the copy in short steps, so `Esc`, a second press of the shortcut, a click or scrolling stop the wait and nothing is sent. The line under the popover says the text was copied with ⌘C from the app (source not verified), then follows the request: "Request to <provider> started" once it began, "<provider> received the text" once a reply came, and "failed after it started · delivery unknown: the text may have reached <provider>" if an error came after the start (for example a network failure, where Glossa cannot know whether the text left the Mac). Only a failure before anything was sent (no key, Keychain unavailable) says "Not sent". Stopping cannot recall text that was already sent. Auto-replace is still not used on copied text.
- **When Glossa does not send**: if the copy looks untrustworthy (it arrived late, another app or field took focus, the selection or clipboard changed again, the length does not match, or the clipboard holds a protected item), nothing is sent and a message says why. If Glossa cannot tell which field is focused, it sends no ⌘C at all and opens the text box with a note: type or paste instead (apps that report no focused field no longer auto-send). If the clipboard did not change in the short wait, the text box opens with a note that a slow app may still write to the clipboard later and that nothing was sent. Secure fields and a known-empty selection stay blocked as before.
- **Focus and cancel safeguards (Builds 12 and 13)**: the front app, focused field and selection are read at three points only (just before ⌘C, when the clipboard is first seen to change, and just before the text is used); the 10 ms steps look at the clipboard, not at focus. Glossa also listens for the focus and front-app change events of the app, so a swap between two of those reads is noticed when the app reports it, and nothing is sent. If those events cannot be observed for an app (for example Accessibility is not granted to Glossa, or the app refuses observers), Glossa sends no ⌘C and opens the text box with a note: type or paste instead. If you press `Esc`, click or scroll while the copy is landing, Glossa never writes to the clipboard (it cannot tell who wrote it, and a restore could overwrite another app's newer data) and shows a warning that stays on screen until you press `Esc` or its close button (starting a new capture does not remove it): the clipboard may hold, or may still receive, the selected text or something another app copied; clear it if that text is sensitive. A copy that Glossa rejected shows the same kind of warning; an empty or missing copy opens the text box with a note instead. The previous clipboard is no longer put back after a normal capture either, and the line under the popover says "selection stays on your clipboard" after a translate.
- **Automatic copies skip a clipboard that changed during the request (Build 14)**: the polished result is copied to the clipboard on its own only if nothing else was copied while the request ran. If something was, your newer copy is left alone, the popover says the result was not copied, and the Copy button copies it. Auto-replace's clipboard fallback follows the same rule and does not try the paste fallback in that case. macOS cannot make this check atomic, so a copy at the very same instant, or a clipboard manager that re-writes the clipboard, can still cause a skip or an overwrite. After polish the line under the popover now says the polished text replaces the selection on your clipboard unless you copy something else first. A clipboard warning is now kept (not replaced) when you start a new capture, and for 3 seconds after a cancelled copy a new capture is refused with a note to wait and retry.
- **Unused copies and warnings (Build 15)**: the 3-second hold now follows every ⌘C whose text Glossa did not use (cancelled, even if the clipboard had already changed; rejected; empty; or no change), because a changed clipboard does not prove your copy has landed. These cases say the selection can still arrive later. Waiting does not make the next capture certain: a slow app can copy after the hold ends, and a capture that was accepted is not held, so if another program's write was taken as your copy, your real copy can still arrive afterwards. Clipboard warnings are no longer limited to the latest three: each stays until you press Esc or the close button, and the warning window scrolls.
- **Late-copy advice stays on screen (Build 17)**: when ⌘C was sent but nothing usable came back (no change, or no text), the advice that your selection may still reach the clipboard is now also shown in the warning window, which stays until you press `Esc` or its close button and keeps clear of the popover where the screen has room. Before, it was only a note in the text box and was lost on a click, scroll or submit. With that warning up, the first `Esc` closes it and the next one closes the text box. The User Guide and Settings text now describe when polish copies or replaces.
- **Warning messages are no longer cut off (Build 16)**: the small warning window now grows to fit its whole text (it was limited to two lines), scrolls only if a message is taller than the window may be, and keeps long passing messages on screen longer (3.5 to 12 seconds). A click or scroll elsewhere still closes a passing message at once.
- **Limits of the check**: macOS does not tell which app wrote the clipboard, so a program that writes at the same moment can be mistaken for your selection, and it is not possible to exclude that; for the same reason Glossa does not restore the clipboard at all. Focus at the exact instant of the copy cannot be proved: accessibility notifications can be missed or delayed, and a swap that raises no event and is over before the next of those reads is not detected. In browsers the focused element may be the whole web area, so a focus move inside a page is noticed only if the browser reports it (not verified); web pages that report a zero-length selection range are not length-checked. A copy that lands after the short wait may leave the selected text on the clipboard. A password-manager entry on the clipboard before the shortcut is replaced by the copy and is not written back. Tested offline only; not yet tested in real apps, with real providers or with real clipboard managers.
- **Tests no longer touch your login Keychain**: the default test scripts build with a flag that removes the system Keychain calls and use an in-memory store; guard scripts check the sources and the test binaries. The test that uses the real Keychain moved to `Tests/real_keychain_owner_approval_only/` and runs only with the owner's approval.
- Auto-replace no longer leaves the polished text on the clipboard when the replacement is confirmed.
- A polish reply cut off at the length limit is now reported as an error instead of being shown or copied.

---

### 🌟 Previous Release: v1.2.1

- **Strict Read-Only Surface Detection**: Implemented a positive-confirmation editability engine (`InPlaceTextReplacer.isElementEditable`). Accessibility elements are strictly classified as editable only upon explicit attribute write permission or confirmed editable container ancestry.
- **Seamless Popover Dialog Fallback**: When English Polish (`⌥⇧R` / `⌥Return`) is triggered on an uneditable surface (such as static web articles in Safari/Chrome, Preview PDF pages, or read-only documents) with auto-replace enabled, Glossa automatically falls back to opening the standard popover dialog at the selection bounds. The polished text streams visibly in the dialog and auto-copies to the clipboard with the confirmation toast ("✓ Copied to Clipboard!").
- **Multi-App Editability Protection**: Explicit exclusion of non-editable bundles (`com.apple.Preview`, `QuickLook`) and non-editable roles (`AXStaticText`, `AXHeading`, `AXImage`, `AXWebArea`, `AXGroup`, `AXScrollArea`) prevents disruptive synthetic keystroke injections into static text.

---

### 🌟 Previous Release: v1.2.0

- **Direct In-Place Auto-Replacement (`⌥⇧R`)**: When enabled, English Grammar Polish directly replaces the selected text in your active application (TextEdit, Notes, Safari, VSCode, Slack, etc.) without opening the Glossa popover window.
- **Pulsing Selection Visual Indicator**: A glowing, non-activating floating highlight pulses over your selected text on screen while Glossa processes the rewrite, providing intuitive visual feedback without stealing keyboard or window focus.
- **Two-Tier Replacement Architecture**:
  - **Tier 1 (Accessibility API)**: Direct attribute write via `kAXSelectedTextAttribute` for instant zero-clipboard mutation in native AppKit editors.
  - **Tier 2 (Synthetic Cmd+V Fallback)**: Automated synthetic paste fallback for WebKit, Chromium, and Electron applications.
- **Settings Toggle & Accessibility Status (`SettingsView`)**: New "English Polish Behavior" configuration panel featuring the "Auto-replace selected text on Polish" toggle, real-time Accessibility permission badge, and deep link to macOS Privacy & Security settings.
- **Tactile Haptic Feedback**: Subtle physical haptic confirmation (`.alignment`) upon successful text replacement.
- **Transient Error & Cancellation HUD**: Pressing `Esc` immediately cancels the in-flight rewrite and dismisses the overlay. API errors display a transient floating HUD anchored near the selection without cluttering your workspace.

---

### 🌟 Previous Release: v1.1.0

- **Brand Rebranding & Polish**: Fully rebranded from LingoBar to **Glossa** (`com.glossa.macos`), featuring unified iconography, updated bundle identifiers, and cohesive macOS dark-mode styling.
- **Natural Spoken Sinhala Translation (`⌥Space` / `⌥⇧L`)**: Real-time translation between English and natural, conversational Sinhala (ස්වභාවික කථන සිංහල), designed specifically to avoid rigid literal translations.
- **Instant Grammar Polisher & Rewrite (`⌥⇧R`)**: One-stroke professional English rewrite that polishes tone, grammar, and sentence structure.
- **Custom Branded DMG Installer**: Production installer with a high-resolution dark-mode background, aligned drop targets (Application icon and `/Applications` alias), and Gatekeeper notarization guidance.
- **In-App Update Checker**: Menu item and About view action (`Check for Updates...`) linking directly to official GitHub releases.
- **Launch at Login**: Native macOS background startup integration using Apple's modern `SMAppService.mainApp` API.
- **Multi-Engine AI Support**: Bring your own API key for **Groq** (ultra-fast Llama 3 models), **OpenAI** (GPT-4o / GPT-4o-mini), or **Google Gemini** (Gemini 1.5 Flash / Pro).
- **Zero-Footprint Security**: API keys are isolated and encrypted inside the Apple macOS Keychain (`kSecClassGenericPassword`). No intermediate proxy or telemetry servers.
- **Bilingual In-App Documentation**: Comprehensive, interactive User Guide in English and Sinhala built right into the app window.

---

### 📦 Downloads & Verification

| Asset | Description |
| :--- | :--- |
| **`Glossa-Installer.dmg`** | Recommended drag-and-drop installer for macOS |
| **`Glossa-macOS.zip`** | Portable standalone application bundle |

#### System Requirements
- **macOS Version**: macOS 13.0 (Ventura), macOS 14.0 (Sonoma), macOS 15.0 (Sequoia), or later.
- **Architecture**: Universal binary support (Apple Silicon M1/M2/M3/M4 & Intel x86_64).
- **Permissions**: Accessibility permission is required for global hotkey capture and in-place text replacement.

#### Checksums
SHA-256 checksums are attached alongside each asset file (`.sha256`) for cryptographic integrity verification:
```bash
shasum -a 256 -c Glossa-Installer.dmg.sha256
```

---

*Engineered with precision in native Swift 6 and SwiftUI by [Sajana Karunarathna](https://www.linkedin.com/in/sajanakaru).*

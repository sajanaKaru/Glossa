# Glossa — Real-World End-to-End Scenarios (1.2.2 Build 17)

**Any step on a real Mac, app, key or provider needs the owner's permission, asked fresh each time, through CTO.**

All names and texts are made up. Use a test API key. Auto-replace is **on** unless stated.

## 1. Two chats, same sentence (M1)
1. In a Slack message box and in a Notes note, type `Can you review the PR today?`.
2. Select it in Slack, press `⌥⇧R`, and at once click into Notes and select the identical sentence.
3. Expect: neither is changed. If nothing else was copied while the request ran, the HUD says the app or selection changed and the polished text is on the clipboard. If something was, your newer copy is kept and the HUD says the polished text was not copied.
4. Repeat inside one app: two Slack channels, then the same sentence twice in one TextEdit document.

## 2. Terminal in front (M1)
Start a polish in Mail, switch to Terminal before it finishes. Expect nothing typed into Terminal.

## 3. Train Wi-Fi (M2)
Select three paragraphs, press `⌥⇧R`, turn Wi-Fi off while the overlay pulses. Expect the original paragraphs and previous clipboard to be untouched. Repeat with auto-replace off: the popover shows an error and no partial text.

## 4. Very long report (M2)
Polish about 1,500 words. Expect the length-limit message, never a shortened replacement.

## 5. Editor with only a caret (M4)
In VS Code, with a line such as `DB_PASSWORD=example-not-real` and nothing selected, press `⌥Space`. Expect no request containing that line: a caret with no selection opens the manual input pill. Note which message, if any, appears.

## 6. App that hides its selection (SEC-41, SEC-97 to SEC-100)
Copy an image first. In an app where Glossa cannot read the selection through Accessibility, select a sentence and press the translate shortcut, then polish. Expect the request to start with no extra click, the popover to name the source app (marked "source not verified") and say "Request to <provider> started", then "received the text" (or "delivery unknown" after an error that came once it started; "Not sent" only when nothing left Glossa), and `Esc` (or a second press of the shortcut) to stop it. `Esc` cannot recall text already sent. Afterwards, after translate, the clipboard holds the text you selected (Glossa never restores it or overwrites it, and the banner says "selection stays on your clipboard"); after polish the banner says the polished text replaces the selection on the clipboard unless you copy something else first, and it does so when the reply arrives. The image you copied first is gone, as it would be after any copy. **Polish while another program copies:** press the polish shortcut with a slow provider (or throttled network), and before the reply arrives copy different text in another app. Expect the popover to show the polished text with "Clipboard changed while polishing, so the result was not copied. Press Copy to copy it.", your newer copy untouched, and the Copy button to copy the result. With auto-replace on and a target that cannot be replaced, the same applies: expect a HUD that the text was not copied. Record whether a clipboard manager that re-writes entries makes the result get skipped. Also press the shortcut again within about 3 seconds after pressing `Esc` while the copy was landing: expect no copy and a warning to wait and retry, and the earlier clipboard warning still on screen. Expect the same hold after a rejected or empty copy, and after `Esc` when another program had already written the clipboard. Make several warnings pile up: none disappears, the list scrolls, and each can be read in full. Repeat with a different selection, then the same one twice: each uses its own text. Then try to break it: quickly switch apps or fields right after pressing the shortcut, and write to the clipboard from another program (for example a clipboard utility) at the same moment. Expect no request and a message in nearly all cases. A program that writes to the clipboard at that same moment (inside the ~200 ms check) **can still cause other text to be sent**: macOS gives no way to exclude it, so record what happens rather than expecting it never to. Also try: pressing `Esc` or clicking in the first ~50 ms after the shortcut (expect a warning that stays on screen until you press `Esc` or click its close button (a new capture does not remove it), and is not removed by the click or scroll that caused it; it says the clipboard may hold the selected text or another app's data and that Glossa left it alone; with a clipboard manager running, check that its own newer entry is not overwritten and record whether the warning was seen); pressing it when Accessibility is not granted to Glossa or in an app that refuses accessibility observers (expect no ⌘C and a type-or-paste note); and a **browser page** where focus moves between DOM fields (focused element may be the web area: record whether Safari, Chrome and Firefox report the move, since this is unverified; accessibility notifications can be missed or delayed and focus is read only before ⌘C, at the first clipboard change and just before use, and a web area's selection range may be unreliable). Also try an app with no focused field (expect a note to type or paste, no ⌘C sent) and one where the copy is slow (expect the text box with a note about a late clipboard write, plus a warning window beside it, not over it, that stays after you click elsewhere, scroll or type and submit; the first `Esc` closes the warning). Auto-replace is not used here. Also run translate then polish (and polish then translate) in a row, including one with the provider unreachable: the banner must describe the newest request, never "received" from the earlier one. Offline coverage only: `./Tests/e2e/run.sh` (`CaptureQA`, real controller, input router and timers, fake focus events and fake warning window; no real AX observer, NSEvent monitors, windows or apps); the live steps are not run.

## 7. Wrong key box (L4)
Paste a `gsk_…` key under OpenAI and Gemini, and an `sk-ant-…` key under OpenAI. Expect rejection with no network request. Then confirm a real key of each provider (including a Gemini `AQ.` key if available) passes.

## 8. Upgrade from 1.2.1 (H1, M3, L5)
Install 1.2.1, grant Accessibility, save keys, replace with 1.2.2. Expect the app to launch, keep the grant and keys, and polish successfully with each provider.

## 9. Replace the imported Groq key (REG-06)
Save a Groq key, press **Clear Key**, save a different `gsk_` key, reopen Settings, then polish with Groq. Expect the new key shown and used. At `03b6072` the app reported "Groq API Key not configured"; fixed from Build 6. Repeat for OpenAI and Gemini as controls.

## 10. Several providers across an upgrade (SEC-04)
With 1.2.1 save a made-up Groq, OpenAI and Gemini key. Install 1.2.2 and open it. Record every password prompt (how many, what "Always Allow" does, what "Deny" shows). Release notes must tell users to expect them.

## 11. Cut-off replies from each provider (SEC-23)
Run `./Tests/e2e/run.sh`. It covers Gemini, OpenAI and Groq shapes with clean, cut, reset, stalled, token-limit, filtered, damaged and error replies, in both popover and auto-replace modes.

## 12. Password manager, then an app that hides its selection (SEC-62)
Copy a made-up password from a password manager that marks it `org.nspasteboard.ConcealedType` / `org.nspasteboard.TransientType`. Trigger Glossa in an app that needs the copy fallback. Expect the password NOT to be written back (clipboard emptied or holding only Glossa's own kept result), and, if the manager's entry is still on the clipboard when the shortcut copies, a message and no request. Markers declared with no data are handled in Build 10 (offline tests only); confirm with a real password manager.

## 13. Slow or remote app (SEC-63)
With auto-replace on, polish in a remote-desktop window or a heavily loaded Electron app while the clipboard holds `OLD CLIPBOARD`. Expect the polished text or nothing, never `OLD CLIPBOARD`.

## 14. Every model in the picker (REG-07, REG-08, REG-09, REG-09b)
Before each release run `check_models.py` (see its header) with a key for each provider (Gemini list: `gemini-3.5-flash-lite`, `gemini-3.6-flash`, `gemini-3.8-flash`, `gemini-3.1-flash-lite`). Every offered model must pass. Confirm `gemini-3.6-flash` and `gemini-3.8-flash` send `reasoning_effort=low` and `max_tokens=4096`, and `gemini-3.8-flash` uses a `60s` timeout (`Connection timed out (60s)` in Settings; model timeout message in popover/auto-replace). Then, in the app, polish one paragraph and about 25 lines with each model and record any time-outs or length-limit messages.

## 15. Clear Key after a real upgrade (SEC-04b)
Export the current Glossa settings and note which keys exist. Quit 1.2.1, start 1.2.2, and let the owner answer each Keychain prompt. Check Accessibility still works and saved keys show. Before Clear Key, make sure the owner has the key to paste again: it is erased. Clear, read the notice, reopen Settings, check Keychain Access, save the key again, test the connection. Restore 1.2.1 and note what it can still read.

## 16. Old notice after reopening (UI-02)
After scenario 15 shows a notice, close Settings without saving (X, Cancel, or title-bar button), delete the empty entry in Keychain Access, reopen Settings. Expect no old notice or error; bringing an already-open Settings window forward preserves its current state. Automated offline check: `./Tests/e2e/run_scope.sh` (`ReopenQA` 16/16).

## 17. Slow editor (REG-11)
Auto-replace in a heavily loaded web editor. Count the copies of the polished text: exactly one, or a "couldn't confirm" message with none.

## 18. Gemini JSON-array errors & status codes (REG-10)
Trigger Gemini `400` (`INVALID_ARGUMENT`), `404` (`NOT_FOUND`), `429` (`RESOURCE_EXHAUSTED`), `503` (`UNAVAILABLE`), and an in-stream array error across polish, translate, and Test Connection. Expect `(status, CODE)` in UI messages, billing guidance on quota errors, status+code only in `[Glossa]` logs, and prose `status` values redacted. Automated offline check: `./Tests/e2e/run_scope.sh` (`ErrorCodeQA` 36/36).

## 19. Clipboard during polish (SEC-105, SEC-106)
Copy a made-up note. With auto-replace on, polish in TextEdit (direct write) and then in a Safari text area or VS Code (paste fallback). Expect the text replaced, and record whether the note is still on the clipboard. Repeat, copying something else before the reply: TextEdit should still replace; where paste is needed expect no replacement, your newer copy kept, no popover and a HUD (its whole text must be readable, near a screen edge too, and it should stay about 10 s unless you click or scroll). With auto-replace off, polish a selection Glossa reads through Accessibility: the note is expected to be overwritten by the result (accepted risk).

# Glossa 1.2.2 (16): open bugs and limitations

Date: 5 Dec 2026. Branch `feature/shortcut-no-confirm-v1.2.2`, product code at `791308c`.

**Evidence** says how each item is known:
- **Test**: an offline test shows the behaviour, with fakes for Accessibility, windows and events and a private clipboard.
- **Source**: read from the code only.
- **Live (earlier)**: seen in an earlier owner-approved or QA run, not repeated.

The numbered steps are for a real Mac. **None of them was run for this report**, and any real-app, real-key or Keychain step needs the owner's fresh permission. Use made-up text only. Severity is the developer's rating unless a review is named.

## Fixed in this build

### F1. Warning messages cut off after two lines (Medium, fixed, Test)
1. Turn auto-replace on and polish a selection in a Safari text area.
2. Copy something else before the reply arrives.
- Expected: the whole message is readable.
- Actual before Build 16: two lines only. Any longer passing message was affected, including provider and key errors.
- Now: the window fits the text, scrolls only if oversized, and stays 3.5 to 12 s. `CaptureQA` renders 63 fixed messages. The real panel on screen was not seen.

## Open

### O1. Auto-replace drops the result when the clipboard changed (Medium, open, Test)
1. Auto-replace on. Polish text in an app that needs the paste fallback (Safari text area, VS Code).
2. Before the reply, copy something else.
- Expected by the feature: the text is replaced.
- Actual: not replaced, your newer copy is kept, the result is not stored anywhere, and a passing message says so.
- Note: the direct Accessibility write still replaces. The guard stays until the owner decides otherwise.

### O2. A copy later than the 3 s hold is taken for the next one (Medium, open, Test `cap-limit-late-after-hold`)
1. In a very slow app that hides its selection, select text A and press the shortcut, then `Esc`.
2. Wait more than 3 s, select text B and press the shortcut while A's copy is only now arriving.
- Expected: B is sent, or nothing.
- Actual: A can be sent.

### O3. No hold after an accepted capture (Medium, open, Test for the missing hold; the consequence is from Source)
1. Another program writes the clipboard just after the shortcut, so its text is taken as the selection (see A2).
2. Your real copy arrives afterwards; press the shortcut again at once.
- Expected: the new capture waits for the old copy.
- Actual: there is no wait, so the old copy can be taken as the new one.
- A hold here would also delay every repeated shortcut.

### O4. A click or scroll elsewhere closes a passing message at once (Low, open, Test of the input rules)
1. Cause O1.
2. Scroll or click in the app before reading the message.
- Expected: the message stays long enough to read, especially when the result is gone.
- Actual: it closes immediately and cannot be reopened.

### O5. `Esc` in any app dismisses all clipboard warnings (Low, open; Test for `Esc` dismissing, Source for "any app")
1. Make two warnings appear: stop a copy with `Esc` as it lands, then press the shortcut again within 3 s.
2. Press `Esc` in another app for an unrelated reason.
- Expected: unread warnings stay.
- Actual: all are cleared together.

### O6. A new passing message under warnings can be out of view or replaced (Low, open, Source)
1. Leave several warnings up until the window scrolls.
2. Cause a passing error, then a second one.
- Expected: both are noticed.
- Actual: the newest is added at the bottom, possibly below the fold, and replaces the earlier passing one.

### O7. "Check whether your text was replaced" when it certainly was not (Low, open; Test for the outcome, Source for the wording)
1. Auto-replace on, make the target change or become read-only, and copy something before the reply.
- Expected: the message says the text was not replaced.
- Actual: the same "check whether" wording is used for every such case.

### O8. "Copied to clipboard" could be shown with nothing copied (Low, open, Source)
1. A provider reply that contains only control characters reaches auto-replace.
- Expected: a message that nothing was copied.
- Actual: "Could not replace text. Polished text copied to clipboard." Not expected in normal use.

### O9. Keychain password prompt after an upgrade (Medium, open, documented in release notes, Live (earlier), SEC-04)
1. Save a key in 1.2.1, install 1.2.2 over it, start it and translate.
- Expected: no prompt.
- Actual: macOS asks for the login password, once per saved key. Cause: ad-hoc signing.

### O10. Clear Key can leave an empty Keychain entry (Low, open, documented, Live (earlier), SEC-04b)
1. Save a key with an older build, update, press Clear Key.
- Expected: the entry is deleted.
- Actual: where macOS refuses the delete (-25244), it is overwritten with a blank and stays; Settings says so.

### O11. Another local program can pose as Glossa to the Keychain (Medium, open, documented, Source)
1. Sign another program ad hoc with the identifier `com.glossa.macos`.
- Expected: it cannot satisfy Glossa's key access rule.
- Actual: the identifier-only requirement accepts it. Needs a Developer ID certificate and notarization. Not attempted.

### O12. "This device only" key protection has no effect (Low, open, documented, SEC-95)
1. Save a key in an ad-hoc build and inspect its protection class.
- Expected: this-device-only.
- Actual: not enforced until the app has a Developer ID signature.

### O13. `gemini-3.8-flash` is slow and often rate limited (Low, open, Live (earlier), REG-09/12)
1. Choose it with a free-tier key and polish 800 to 1,800 characters several times.
- Expected: a reply within seconds.
- Actual: 8 to 61 s, with 429 and 503 errors seen. Not retested.

## Accepted by the owner (still present)

### A1. Polish can erase clipboard data (High per review, accepted 5 Dec 2026; Test for the overwrite, Source for the race)
1. Copy a note. Auto-replace off. Polish a selection that Glossa reads through Accessibility.
- Expected by a cautious user: the note is still on the clipboard.
- Actual: the result replaces it. Auto-replace fallbacks do the same; if a paste is not seen to land, the note is not restored. A copy made between the check and the write or restore can also be lost.

### A2. Another program's text can be sent as your selection (High impact, accepted with the no-click shortcut; Test `cap-limit-foreign-write`)
1. In an app that hides its selection, press the shortcut while a clipboard tool writes in the fraction of a second Glossa waits for the copy.
- Expected: only your selection is sent.
- Actual: the other text can be sent to the provider.

### A3. The selection stays on, or reaches, the clipboard (Medium, accepted; Test)
1. Copy something, then use the shortcut in an app that hides its selection; also try `Esc` right after the shortcut.
- Expected by a cautious user: the old clipboard comes back.
- Actual: the selected text stays or arrives later; an earlier password-manager entry is not written back.

### A4. Popover or text box with auto-replace on, when there is no safe target (Low, kept by decision; Source)
1. Auto-replace on. Polish read-only text, text in an app that hides its selection, or with nothing selected.
- Actual: the popover or text box opens instead of replacing. Apps with no readable focused field get no automatic copy at all.

## Limits that could not be confirmed

- **Focus swap with no event** (Medium, open): a field change that raises no event and reverses between two focus reads (before ⌘C, first observed clipboard change, evaluation) is accepted. Test asserts it with fakes. Steps on a real app are not reliably repeatable by hand.
- **Browser pages** (unknown, open): switch fields inside a web page right after the shortcut, in Safari, Chrome and Firefox. Whether the move is reported is unverified. Zero-length web selection ranges are not length-checked (Source).
- **Check then write is not atomic** (part of A1): not reproducible on demand.
- **Clipboard managers** that re-write entries may make auto-copy skip (Source).

## Fixed offline, waiting for QA to confirm

- **SEC-62b**: a password-manager marker declared with no data was written back (earlier QA failure). Fixed in Build 10 with unit tests; not tried with a real password manager.

## Not tested (gaps, not known bugs)

Real apps and browsers, the real warning panel, popover, global key, mouse and scroll monitors, the auto-replace wiring in the app delegate, real Accessibility and focus events, real clipboard managers and password managers, OpenAI and current Groq models live, Sinhala translation quality, real network loss, upgrade and Clear Key for every provider, About window, packaging. See `master-qa-test-matrix.md`.

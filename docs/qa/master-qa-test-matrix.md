# Glossa — Master QA Test Matrix

Version under test: **1.2.2 (5)**. "Auto" = covered by `./Tests/run_tests.sh`. "Manual" = needs a Mac with Accessibility granted and a real provider key. Manual rows start as **Not run**.

| ID | Ref | Check | Expected | Type | Result |
|----|-----|-------|----------|------|--------|
| SEC-01 | H1 | `codesign -dv Glossa.app` | flags include `runtime`; build fails otherwise | Build | |
| SEC-02 | H1 | Start the binary with `DYLD_INSERT_LIBRARIES` | library is not loaded; app launches | Manual | |
| SEC-03 | H1 | Update over 1.2.1 | Accessibility grant and saved keys still work | Manual | |
| SEC-10 | M1 | Auto-replace, then switch app before the reply | no paste; HUD "App or selection changed"; result on clipboard | Auto (logic) + Manual | |
| SEC-11 | M1 | Same sentence selected in two apps / two fields / twice in one document | only the original selection can be replaced | Auto (logic) + Manual | |
| SEC-12 | M1 | Edit or deselect the text before the reply | no replacement | Auto (logic) + Manual | |
| SEC-13 | M1 | Reply containing control characters | removed; newlines, tabs, Sinhala joiners kept | Auto | |
| SEC-20 | M2 | Drop the network mid-reply | error; selection and clipboard unchanged | Auto (logic) + Manual | |
| SEC-21 | M2 | Select text long enough to hit `max_tokens` | "hit the length limit"; nothing replaced or copied | Auto (logic) + Manual | |
| SEC-22 | M2 | Clean polish on Groq, OpenAI and Gemini | all three succeed (each must send `stop` and `[DONE]`) | Manual | |
| SEC-30 | M3 | Fresh install on a Mac that has an OpenBot Groq key file | no key appears; no import button | Manual | |
| SEC-40 | M4 | Caret in an editor, nothing selected | no line is copied; manual input pill opens | Auto (logic) + Manual | |
| SEC-41 | M4 | App without Accessibility selection | preview card; no request until "Send" is clicked; `⌥Return` does not send | Manual | |
| SEC-42 | M4 | Same, with an image or rich text on the clipboard | previous clipboard restored | Auto (restore) + Manual | |
| SEC-43 | M4 | Password field / secure keyboard entry | nothing copied or sent | Auto (logic) + Manual | |
| SEC-50 | M5 | `release.sh` with existing tag or release, dirty tree, wrong branch, unpushed commit, lookup error | stops before building or uploading | Auto | |
| SEC-51 | M5 | `--overwrite-published` | replaces assets only if the tag is on `HEAD` | Auto | |
| SEC-60 | L1 | Successful auto-replace through the paste fallback | previous clipboard restored after about 1 s; slow apps still paste the result | Manual | |
| SEC-61 | L1 | Auto-copied result with a clipboard manager and Universal Clipboard on | not recorded by compliant managers; not on other devices | Manual | |
| SEC-70 | L2 | Cross-origin, http or other-port redirect | not followed | Auto | |
| SEC-71 | L2 | Inspect `~/Library/Caches/com.glossa.macos` after use | no cached provider responses | Manual | |
| SEC-80 | L3 | Wrong key, exhausted quota | fixed message only; redacted detail in Console | Auto + Manual | |
| SEC-90 | L4 | Key pasted under the wrong provider | rejected before any request | Auto | |
| SEC-95 | L5 | Save, update, read and clear a key | works; **device-only class is not enforced on ad-hoc builds** | Auto + Manual | |
| SEC-96 | L6 | README privacy note | matches observed behaviour | Review | |
| REG-01 | — | Translate and polish in the popover (TextEdit, Safari, Slack) | unchanged; polish auto-copies | Manual | |
| REG-02 | — | Auto-replace in TextEdit, Notes, Safari field, Slack, VS Code | replaces, or falls back to the popover | Manual | |
| REG-03 | — | Read-only surface (Preview PDF, web article) | popover fallback; no keystrokes injected | Manual | |
| REG-04 | — | `Esc` during auto-replace; Test Connection and Save in Settings | cancels cleanly; saves valid keys | Manual | |
| REG-05 | — | About window | shows 1.2.2 (5) | Manual | |

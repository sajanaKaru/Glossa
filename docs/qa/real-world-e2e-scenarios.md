# Glossa — Real-World End-to-End Scenarios (1.2.2)

All names and texts are made up. Use a test API key. Auto-replace is **on** unless stated.

## 1. Two chats, same sentence (M1)
1. In a Slack message box and in a Notes note, type `Can you review the PR today?`.
2. Select it in Slack, press `⌥⇧R`, and at once click into Notes and select the identical sentence.
3. Expect: neither is changed, the HUD says the app or selection changed, and the polished text is on the clipboard.
4. Repeat inside one app: two Slack channels, then the same sentence twice in one TextEdit document.

## 2. Terminal in front (M1)
Start a polish in Mail, switch to Terminal before it finishes. Expect nothing typed into Terminal.

## 3. Train Wi-Fi (M2)
Select three paragraphs, press `⌥⇧R`, turn Wi-Fi off while the overlay pulses. Expect the original paragraphs and previous clipboard to be untouched. Repeat with auto-replace off: the popover shows an error and no partial text.

## 4. Very long report (M2)
Polish about 1,500 words. Expect the length-limit message, never a shortened replacement.

## 5. Editor with only a caret (M4)
In VS Code, with a line such as `DB_PASSWORD=example-not-real` and nothing selected, press `⌥Space`. Expect no request containing that line. If a preview card appears, nothing is sent until clicked; press `Esc`.

## 6. App that hides its selection (M4, L1)
Copy an image. Select text in an app where Glossa shows the preview card. Expect the card, then after `Esc` the image still on the clipboard. Click "Send" on a second run and confirm only the shown text is processed. Auto-replace is not used here.

## 7. Wrong key box (L4)
Paste a `gsk_…` key under OpenAI and Gemini, and an `sk-ant-…` key under OpenAI. Expect rejection with no network request. Then confirm a real key of each provider (including a Gemini `AQ.` key if available) passes.

## 8. Upgrade from 1.2.1 (H1, M3, L5)
Install 1.2.1, grant Accessibility, save keys, replace with 1.2.2. Expect the app to launch, keep the grant and keys, and polish successfully with each provider.

# Feigu 飞咕 · Google Chromecast Voice Remote for macOS

[中文](README.md) · [English website](https://tangyamao-zhiyi.github.io/Feigu/en/) · [Download 0.3.90 and checksums](https://github.com/tangyamao-zhiyi/Feigu/releases/tag/v0.3.90)

Dictate Chinese in WeChat, WeCom, ChatGPT, Codex and Doubao, save WAV clips, control slides or use push-to-talk in Skydive. Feigu runs on Apple silicon. Choose **English** or **中文** at the top of the app. The language selector changes Feigu’s interface. Speech recognition uses the on-device Chinese model.

## New in 0.3.90

The installer and the [connection guide](docs/en/pairing.png) now explain how to pair on another Mac. The guide hides once Bluetooth connects.

**If the remote is missing on the new Mac**, disconnect from the first Mac, open Bluetooth settings, then hold **Back and Home together for about 3 seconds**. When the light pulses, release and connect **Chromecast Remote**.

**Optional unpairing**. While connected to the first Mac with Daily mode on, hold the **bottom-left Power button for 3 seconds**. Release and confirm Forget This Device on that Mac. This removes the old pairing without factory resetting the remote.

### WeChat and WeCom

**WeChat** starts with a preview. To type at the cursor on release, turn on **Daily mode → WeChat → Insert on release**. To make a tap of White press Return once, also enable **White to send**. Direct entry alone never enables sending.

1. Open File Transfer in WeChat and click the empty message box. Hold Black to speak Chinese and release. Wait for the words to appear.
2. Verify the recipient and the **entire draft**, including any text already there. Feigu may only see the window. Stay in the chat and tap White once within 60 seconds. Check the result in WeChat. If Return is set to add a line, White may do that too.
3. Send manually after typing, clicking, switching, inserting through the preview or waiting longer than 60 seconds. Exit pointer mode before dictating. Black never sends in WeChat or WeCom.

**WeCom** can insert after checking the selected chat and message box in the main window. Review the recipient and text, put the caret at the end, then tap White. If verification fails, copy the text from Feigu within 60 seconds and paste it yourself.

**Test without sending.** Select **Tests & Diagnostics → Test tap without sending**. Dictate directly in WeChat and tap White. This check also blocks sending in Codex and other chats. Clear the test text, click **End check** and look for **Dictation on**. Dictate a new WeChat draft. Wait for any active Codex response to finish before tapping White.

### Switch Mac

Install Feigu on both Macs. Set permissions, a recording folder and WeChat options separately on each. Finish recording or dictating, click **Switch Mac → Disconnect Feigu and open Bluetooth** on the first Mac. This turns off auto-connect there. Disconnect the remote in Bluetooth if needed and keep the pairing. Connect it in Bluetooth on the second Mac, then click **Connect** in Feigu. If needed, [hold Back and Home for about 3 seconds](https://support.google.com/chromecast/answer/10089168?hl=en) until the light flashes. Only one Mac controls the remote at a time.

## Choose a remote

Look for **Google Chromecast Voice Remote G9N9N**. Ask the seller for a photo of the model label and confirm Bluetooth microphone support and returns. No streaming stick is needed. Our test unit reports A0, firmware 26.2 and HID 0x0110 over Bluetooth. Similar-looking replacements and other revisions may behave differently. Test both voice and directional keys.

## Install and try it

Recording requires macOS 13 or later. Daily mode and dictation require macOS 26 or later. Install a local Chinese speech model before dictating.

> [!IMPORTANT]
> The [Apple silicon installer](https://github.com/tangyamao-zhiyi/Feigu/releases/download/v0.3.90/Feigu-0.3.90-macOS-arm64.pkg) is a development build with **no Developer ID installer signature or Apple notarization**. It installs both the app and the system-wide FeiguMic audio plug-in with administrator approval. End calls, stop recordings, save work and quit older copies first. Compare the SHA-256 checksum against the release. If macOS blocks installation, keep security protections enabled. You can also build the app alone.

1. Pair your remote in System Settings → Bluetooth. Launch Feigu (飞咕) from Applications. Choose the language at the top.
2. Allow Bluetooth and verify the device. For Daily mode, grant Accessibility to the current app in Privacy & Security. Return to Feigu and click Recheck. Choose a writable recording folder and click **Confirm & Enable**. If you cancel, choose **Choose folder & enable…** later. If an earlier folder is unavailable, reconnect the volume or select a new folder.
3. Click inside an empty supported AI chat composer. Hold the black voice button, speak Chinese, then release. Wait for the draft. Try a second phrase and tap the separate Back arrow once to undo it.
4. To send, review the entire draft and destination. Put the cursor at the end with no selection and tap the white center once. Codex and Skydive may act on instructions. A chat that uses Return for new lines can insert a line break. Check before retrying.

ChatGPT web and Codex desktop support drafting while a response is in progress when the field is editable. Wait for the response to finish and send manually. Feigu does not queue an early press.

## Daily mode controls

[Interactive remote](https://tangyamao-zhiyi.github.io/Feigu/en/#keys) · [Save the PNG](docs/en/feigu-guide.png) · [Editable SVG](docs/en/feigu-guide.svg) · [App preview](docs/en/window.png) · [Pointer mode preview](docs/en/window-wide.png)

![Feigu 0.3.90 controls, WeChat dictation and switching Macs](docs/en/feigu-guide.png)

| Button | Tap | Hold |
| --- | --- | --- |
| Home | Choose a window. **Double-tap to copy a full display.** | Hold 1.2s and release to toggle pointer mode. |
| Ring | Scroll up/down. Move the caret, scroll horizontally or change slides with left/right. Choose windows or move the pointer in four directions. | Accelerate the pointer until release. In normal mode, repeat scrolling or caret moves. Slides advance one step per press. |
| White center | Open the selected window, send a focused chat draft or click in pointer mode. | Hold 2s in normal mode to begin recording. |
| Black voice | Send unchanged dictation within 60s in supported AI chats. | Dictate at the caret. In Skydive voice mode, transmit while held. |
| Separate Back arrow | Exit Mission Control or a show. In chat, undo a recent dictation segment or delete one character before the caret. | Hold 1s and release to minimize a regular window. |
| Side volume + / − | Adjust Mac volume. | Hold 0.6s and release to zoom using macOS Zoom shortcuts if enabled, or a supported app menu. |
| Mute | Mute or unmute while idle. Tapping during a recording has no effect. | Hold 2s to stop recording and save WAV. |
| YouTube | Show or minimize Feigu. | Hold 1.2s to return to an open PowerPoint or remembered presentation. |
| Netflix | Enter, cancel or leave Skydive voice mode. | Only at the relay prompt, hold 2s after checking microphone use to allow and remember this remote. |
| Input | Switch to the previous app or restore the hidden app. | Hold 1s and release to hide the current app, keeping its windows open. |
| Power | No action. | Hold 3s and release to request unpairing. Confirm in macOS to forget the remote. |

**Choose a window.** Tap Home and wait for Mission Control. Use the ring to select a window on the current desktop. Check the blue tick or the window name and tap White to open. Back or Home cancels. A split Codex window counts once. Separate Chrome windows remain selectable.

**Copy a screenshot.** With Feigu idle, double-tap Home quickly. Allow Screen Recording when prompted, return to the desired screen and try again. Feigu copies a PNG of the display under the pointer to the clipboard. Paste it with ⌘V. Feigu does not automatically save, paste or send it.

**Move and click.** Hold Home for 1.2s and release. Tap the ring for fine adjustments or hold to accelerate. Release to stop. White clicks at the pointer, including on Dock icons. **A focused AI chat composer takes priority and White may send its draft.** Move focus out of the composer before using White to click elsewhere.

**Give a presentation.** When Feigu locates PowerPoint’s slideshow button and moves the pointer there, tap White to start. Leave pointer mode to use the ring for slides. Tap Back to end the show. Turn a slide with the ring once in a web or Codex presentation before switching away so Feigu can remember it.

Undo applies only to recent, unchanged text in the same chat. Moving the cursor alone preserves the order. Editing, sending, disconnecting or restarting can invalidate history. Back cannot recall a sent message. Use Play or Copy beside a saved recording and keep the source file until it is pasted.

## Skydive and privacy

If FeiguMic is missing, install the full package on this Mac. If the plug-in is installed but still unavailable, save work and restart this Mac. Ordinary dictation works without the plug-in.

Open the Skydive panel with an empty field and no active task. Tap Netflix once, wait for readiness, hold Black and wait for the listening cue before speaking. Release to cut audio. After the response, hold again. Tap Netflix to leave.

FeiguMic temporarily changes the Mac’s default input and Feigu attempts to restore it on exit. Other applications sharing system capture may hear you. If a relay prompt appears, first check Control Center for Skydive alone and stop other recording, sharing or call activity. Only remember a remote you trust. Revoke that choice in Daily mode. [Plug-in installation and removal (Chinese)](Driver/安装与恢复.md).

Chinese dictation runs locally. Accessibility is used to check the active app, focused field, draft and cursor. Text inserted into a third-party app and audio transmitted to Skydive are subject to that service’s handling.

## Build

On Apple silicon with Swift, Clang, Python 3 and an SDK supporting macOS 26 Speech APIs, run `bash build.sh`. The app is built at `Build/0.3.90/飞咕.app`. Run `bash test.sh` for offline tests and `bash package.sh` to build the full installer. Packaging does not install or notarize it.

**智医AI · 唐亚貌 (Tang Yamao)** · [tangyamao@gmail.com](mailto:tangyamao@gmail.com) · [Issues](https://github.com/tangyamao-zhiyi/Feigu/issues)

Code and documentation are [MIT licensed](LICENSE). Brand names, artwork, icons and mascots remain reserved. See [credits and third-party notices](NOTICE.md).

# Feigu 飞咕 · Google Chromecast Voice Remote for macOS

[中文](README.md) · [English website](https://tangyamao-zhiyi.github.io/Feigu/en/) · [Download 0.3.58 and checksums](https://github.com/tangyamao-zhiyi/Feigu/releases/tag/v0.3.58)

Dictate Chinese in ChatGPT, Codex and Doubao, save WAV clips, control slides or use push-to-talk in Skydive. Feigu runs on Apple silicon. Choose **English** or **中文** at the top of the app. The language selector changes Feigu’s interface. Speech recognition uses the on-device Chinese model.

## Choose a remote

Look for **Google Chromecast Voice Remote G9N9N**. Ask the seller for a photo of the model label and confirm Bluetooth microphone support and returns. No streaming stick is needed. Our test unit reports A0, firmware 26.2 and HID 0x0110 over Bluetooth. Similar-looking replacements and other revisions may behave differently. Test both voice and directional keys.

## Install and try it

Recording requires macOS 13 or later. Daily mode and dictation require macOS 26 or later. Install a local Chinese speech model before dictating.

> [!IMPORTANT]
> The [Apple silicon installer](https://github.com/tangyamao-zhiyi/Feigu/releases/download/v0.3.58/Feigu-0.3.58-macOS-arm64.pkg) is a development build with **no Developer ID installer signature or Apple notarization**. It installs both the app and the system-wide FeiguMic audio plug-in with administrator approval. End calls, stop recordings, save work and quit older copies first. Compare the SHA-256 checksum against the release. If macOS blocks installation, keep security protections enabled. You can also build the app alone.

1. Pair your remote in System Settings → Bluetooth. Launch Feigu (飞咕) from Applications. Choose the language at the top.
2. Allow Bluetooth and verify the device. For Daily mode, grant Accessibility to the current app in Privacy & Security. Return to Feigu and click Recheck. Choose a writable recording folder.
3. Click inside an empty chat composer. Hold the black voice button, speak Chinese, then release. Wait for the draft. Try a second phrase and tap the separate Back arrow once to undo it.
4. To send, review the entire draft and destination. Put the cursor at the end with no selection and tap the white center once. Codex and Skydive may act on instructions. A chat that uses Return for new lines can insert a line break. Check before retrying.

ChatGPT web and Codex desktop support drafting while a response is in progress when the field is editable. Wait for the response to finish and send manually. Feigu does not queue an early press.

## Daily mode controls

| Key | Tap | Hold |
| --- | --- | --- |
| Direction ring | Up/down to scroll. Left/right to move the caret in a draft, change slides during a show or scroll horizontally elsewhere. | Repeat scrolling or caret movement. |
| White center | Send the current draft, including typed edits. | 2 seconds to begin recording. |
| Black voice | Send an unchanged, dictation-only draft within 60 seconds. | Dictate at the insertion point. In Skydive voice mode, transmit while held. |
| Back arrow | Undo one recent dictation segment, otherwise delete one character before the caret. During a slideshow, end the show. | 1 second, then release to minimize a regular window. |
| Home | Toggle Mission Control. | — |
| Mute | — | 2 seconds to stop recording and save WAV. |
| YouTube | Switch between open AI targets. | — |
| Netflix | Enter, cancel or leave Skydive voice mode. | On the system relay prompt only, hold 2 seconds to allow and remember this remote after checking microphone use. |
| Power | — | 3 seconds to request unpairing. Confirm in macOS to forget the device. |
| Input | — | 1 second, then release to ask the front app to quit, including all its windows. |

Undo applies only to recent, unchanged text in the same chat. Moving the cursor alone preserves the order. Editing, sending, disconnecting or restarting can invalidate history. Back cannot recall a sent message. Use Play or Copy beside a saved recording and keep the source file until it is pasted. For slides, start a PowerPoint slideshow or a supported Codex fullscreen presentation first.

## Skydive and privacy

Open the Skydive panel with an empty field and no active task. Tap Netflix once, wait for readiness, hold Black and wait for the listening cue before speaking. Release to cut audio. After the response, hold again. Tap Netflix to leave.

FeiguMic temporarily changes the Mac’s default input and Feigu attempts to restore it on exit. Other applications sharing system capture may hear you. If a relay prompt appears, first check Control Center for Skydive alone and stop other recording, sharing or call activity. Only remember a remote you trust. Revoke that choice in Daily mode. [Plug-in installation and removal (Chinese)](Driver/安装与恢复.md).

Chinese dictation runs locally. Accessibility is used to check the active app, focused field, draft and cursor. Text inserted into a third-party app and audio transmitted to Skydive are subject to that service’s handling.

## Build

On Apple silicon with Swift, Clang, Python 3 and an SDK supporting macOS 26 Speech APIs, run `bash build.sh`. The app is built at `Build/0.3.58/飞咕.app`. Run `bash test.sh` for offline tests and `bash package.sh` to build the full installer. Packaging does not install or notarize it.

**智医AI · 唐亚貌 (Tang Yamao)** · [tangyamao@gmail.com](mailto:tangyamao@gmail.com) · [Issues](https://github.com/tangyamao-zhiyi/Feigu/issues)

Code and documentation are [MIT licensed](LICENSE). Brand names, artwork, icons and mascots remain reserved. See [credits and third-party notices](NOTICE.md).

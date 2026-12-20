# Flowy

On-device dictation for **macOS**.
Hold a global hotkey and speak. By default, Flowy copies the final text when you release the hotkey. With Accessibility access, it can also type into the focused field. Apple speech recognition is the default; optional Whisper is available as a model download.
No account or subscription.

---

## Install

1. [Download the latest `.dmg`](https://github.com/AryaanSheth/flowy/releases/latest/download/Flowy.dmg) and open it. The app is [not notarized](#gatekeeper).
2. Drag **Flowy.app** into your Applications folder
3. If macOS blocks the first launch because it cannot verify the developer, Control-click **Flowy.app** → **Open** → **Open**. If needed, choose **Open Anyway** for Flowy in System Settings → Privacy & Security.
4. Allow Microphone access to dictate. Apple recognition may request Speech Recognition access. Accessibility is optional and enables direct typing into other apps. Without it, paste from the clipboard.

**Default hotkey:** `⌥ Space` (Alt+Space). Configurable in Settings.

**Requires:** macOS 13 Ventura or later, Apple Silicon

---

## Features

| Feature | Detail |
|---|---|
| **On-device by default** | Apple speech recognition runs on-device where supported. Availability depends on the selected language and macOS. |
| **Optional Whisper** | Download its model on first use for an alternative local recognition engine; this uses additional storage. |
| **Push-to-talk** | Hold the hotkey while speaking and release for the final text. Live streaming is optional and requires Accessibility access. |
| **Voice punctuation** | Say "period", "comma", "new line", "new paragraph", and related commands to insert punctuation and line breaks |
| **Guided onboarding** | First-launch wizard walks through all required permissions |
| **Autosave settings** | Changes save automatically — no Save button |
| **Custom dictionary** | Word-substitution map applied after every transcription |
| **Auto-stop on silence** | VAD detects when you stop speaking and stops recording |
| **History** | Browse and copy your last 20 transcriptions |
| **Autostart** | Optional launch at login |

---

## Gatekeeper

The current Flowy download is not notarized, so macOS may block the first open or say it cannot check the app for malicious software.

**Fix (one-time):** Control-click `Flowy.app` → **Open** → **Open**

If macOS still blocks it, open System Settings → Privacy & Security and choose **Open Anyway** for Flowy.

---

## Permissions

Allow only the permissions needed for the recognition and output method you choose:

1. **Microphone** — required to record dictation
2. **Speech Recognition** — may be requested when using Apple's recognition engine
3. **Accessibility** — optional; enables direct typing into other apps. Without it, Flowy copies the transcription to the clipboard for you to paste.

---

## Build from source

Requires Xcode Command Line Tools:

```bash
xcode-select --install
```

```bash
make build      # release build → target/release/bundle/macos/Flowy.app
make relaunch   # build + kill + relaunch
make dmg        # package distributable DMG
make check      # compile-only (no launch)
```

### Auto-update release setup

Flowy can bundle Sparkle for app updates. Local builds work without Sparkle;
release builds enable it when the Sparkle key material is configured.

1. Run `make sparkle-install` to download `Sparkle.framework` into `vendor/Sparkle`.
2. Generate a Sparkle EdDSA key with `vendor/Sparkle/bin/generate_keys`.
3. Add the public key to the GitHub repository variable `FLOWY_SPARKLE_PUBLIC_ED_KEY`.
4. Export the private key and add it to the GitHub secret `FLOWY_SPARKLE_PRIVATE_ED_KEY`.

Tagged releases upload `appcast.xml` when the private key is present. The app
uses `https://github.com/AryaanSheth/flowy/releases/latest/download/appcast.xml`
as its update feed. Sparkle release notes are embedded directly in `appcast.xml`
so the updater shows a small Flowy-branded changelog instead of embedding GitHub.

---

## Configuration

Settings save automatically. The config file lives at:

```
~/Library/Application Support/flowy/config.json
```

```json
{
  "hotkey": "Alt+Space",
  "autostart": false,
  "dictionary": {},
  "inputDevice": null,
  "maxRecordingSecs": 60,
  "feedbackSoundsEnabled": true,
  "activeMenuBarLabelEnabled": true,
  "vadEnabled": true,
  "vadSilenceSeconds": 0.6,
  "historySize": 20
}
```

---

## Architecture

Pure Swift · AppKit + SwiftUI · no Electron · no web layer

```
Global hotkey (Carbon RegisterEventHotKey)
       │
   AppModel (@MainActor)
       │
   AVAudioEngine + SFSpeechRecognizer partials (on-device)
       │
   dictionary substitution + spoken punctuation
       │
   optional StreamingInjector partial reconciliation ──► focused app
   (fallback / default: final NSPasteboard delivery)
       │
   final pass: amendments / optional local rewrite / translation
       │
   final reconciliation or clipboard fallback
```

---

## License

MIT

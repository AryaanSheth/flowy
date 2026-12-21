# Flowy

Dictation for **macOS**.
Hold a global hotkey and speak. With the default output setting, Flowy copies the final text and tries to type it into the focused field if you grant Accessibility access. Apple speech recognition is the default and runs on-device where supported; optional local Whisper needs a model download.
No account or subscription.

---

## Install

The Install and Features sections describe the v1.2.1 release. Local builds from this repository can differ.

1. [Download the latest `.dmg`](https://github.com/AryaanSheth/flowy/releases/latest/download/Flowy.dmg) and open it.
2. Drag **Flowy.app** into your Applications folder
3. Open **Flowy.app**. If macOS blocks the first launch, see [Gatekeeper](#gatekeeper).
4. Allow Microphone access to dictate. The Apple engine also needs Speech Recognition access. Accessibility is optional and enables direct typing into other apps. Without it, paste from the clipboard.

**Default hotkey:** `⌥ Space` (Alt+Space). Configurable in Settings.

**Requires:** macOS 13 Ventura or later, Apple Silicon

---

## Features

| Feature | Detail |
|---|---|
| **On-device by default** | Apple speech recognition runs on-device where supported. Availability depends on the selected language and macOS. |
| **Optional Whisper** | Download its model on first use for an alternative local recognition engine; this uses additional storage. |
| **Push-to-talk** | Hold the hotkey while speaking and release for the final text. Optional live streaming uses the Apple engine and requires Accessibility access. |
| **Voice punctuation** | Say "period", "comma", "new line", "new paragraph", and related commands to insert punctuation and line breaks |
| **Guided onboarding** | First-launch wizard walks through all required permissions |
| **Autosave settings** | Changes save automatically — no Save button |
| **Custom dictionary** | Word-substitution map applied after every transcription |
| **Auto-stop on silence** | Available with the Apple engine, not Whisper |
| **History** | Browse and copy recent transcriptions; Flowy keeps up to 20 by default |
| **Autostart** | Optional launch at login |

---

## Gatekeeper

If macOS says it cannot verify Flowy, make sure the disk image came from the Flowy release page. In System Settings → Privacy & Security, use **Open Anyway** for Flowy only if macOS offers it and you trust the download.

---

## Permissions

Allow only the permissions needed for the recognition and output method you choose:

1. **Microphone** — required to record dictation
2. **Speech Recognition** — required by the Apple engine, not Whisper. Flowy may request this permission when you use the Apple engine.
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
make dmg        # package a local DMG using Finder
make check      # compile-only (no launch)
```

### Auto-update release setup

Flowy can bundle Sparkle for app updates. A keyless local build does not update
through Sparkle. A local DMG is not proof of Developer ID signing, notarization,
or an installed upgrade.

1. Run `make sparkle-install` to download `Sparkle.framework` into `vendor/Sparkle`.
2. Generate a Sparkle EdDSA key with `vendor/Sparkle/bin/generate_keys`.
3. Add the public key to the GitHub repository variable `FLOWY_SPARKLE_PUBLIC_ED_KEY`.
4. Export the private key and add it to the GitHub secret `FLOWY_SPARKLE_PRIVATE_ED_KEY`.

The release workflow requires both keys to build a configured app and sign
`appcast.xml` against the packaged DMG. Configured release builds use
`https://github.com/AryaanSheth/flowy/releases/latest/download/appcast.xml` as
the feed. The feed embeds generated release notes; the HTML release pages are
separate.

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

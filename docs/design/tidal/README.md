# Tidal Signal

## Native implementation

These are offscreen AppKit/SwiftUI captures, not concept artwork. The recording indicator shows only a wave, then dots during processing. It disappears on every outcome. Check the menu for errors or choose History to recover the latest recording. The decorative wave and its Gaussian texture stay on Welcome.

[Welcome](native/Welcome.png) · [Dictation](native/Dictation.png) · [Library](native/Library.png) · [Listening HUD](native/Listening.png)

The window opens on Dictation preferences. Library groups History and Dictionary. AI and Settings are separate destinations. The Dictation capture uses a private test home with a missing permission, not the permission status of your Mac. The HUD uses synthetic input. These images do not establish live recognition or editor insertion.

## Original concept

![Welcome and recording HUD](Flowy.png)

An original static design study for Flowy, not a working screen. [Editable artwork](Flowy.svg). Use the PNG to judge the texture: some system SVG readers omit the grain and glow.

**Welcome.** Let the wave introduce the product. Keep a single sentence and a clear Get Started action. Keep Set Up Later available without competing for attention. Save the permission explanations for Access and the shortcut for Practice. The opening wave is illustration, not a microphone indicator.

**Recording.** Compress the crest into a live trace. Drive its height from microphone level only while listening; keep it flat for quiet input. Preserve the elapsed time and stop control while the trace changes. On stop, replace the trace with a processing state, not a simulation of continued recording.

**Settings.** Use the dark water background and the same native type, not a smaller copy of the hero. Keep text and fields opaque. Reserve mint for focus, selection and the main action. Show a short trace only when previewing an input. History stays quiet enough for reading.

**Material.** Deep water `#071619`, primary text `#effffc`, supporting text `#ACC7C6`, action `#70F0D7`, action ink `#052524`. Grain is static monochrome texture; the glow follows the crest, not the text. With Reduce Motion, show a fixed microphone and explicit status. With Reduce Transparency or Increase Contrast, remove the glow and grain, keep solid surfaces and outline interactive focus. Never rely on color alone.

**Visual references.** [UPROCK, Sound Waves](https://www.behance.net/gallery/190879233/Sound-Waves) for identity, [Lorenzo D’Ercole, Sparklights](https://www.behance.net/gallery/242249893/Sparklights-Music-driven-Visual-Identity) for audio-driven motion, and [Inspirux, Grainient](https://dribbble.com/shots/24874584-Grainient-Gradient-Resources-Website) for grain. No reference imagery is embedded.

**Review.** Inspected the rendered SVG at 1000 × 800 and 714 × 571 (approximately 480 wide for the Welcome surface). Corrected an overshooting curve in the compact waveform. These are artboard checks, not native layout, keyboard or microphone tests.

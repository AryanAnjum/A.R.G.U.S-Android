# A.R.G.U.S. for iPhone

A native SwiftUI twin of the Android companion app. The phone is only the front end: it sends your
voice and the camera to the ARGUS PC on the same network and shows and speaks the answers. Every
model runs on the PC (`src/allnew.py` in Project_A-R-G-U-S), over the same WebSocket protocol the
Android app uses.

## What it does

| Feature | How |
|---|---|
| Modes: Screen, Live, Assistive, Sign | Chips at the top (`set_mode`). Voice commands like "assistive mode" work too, because the server handles them. |
| Cameras | **Back**, **Front** or **Head-mount** (the USB camera worn on the head and plugged into the PC; its picture is shown live from the PC). When the PC app picks **Phone**, this iPhone's camera turns on for the PC too. |
| Language | **Bangla by default.** The **বাং / EN** buttons at the top (or Settings → Language, or say "speak English" / "বাংলায় বলো") switch the whole app (`set_language`). With Bangla, every mode speaks Bangla and listens in Bangla (Apple speech recognition `bn-BD` / `bn-IN` when the iPhone has it, otherwise English with a note): say "Hey Argus" (also heard as হেই আর্গাস, আগাস, agus, augus, arigus), ask in Bangla, or say "পথ দেখাও", "থামো", "গাইড বন্ধ করো". With English, everything is English. The chat shows the Bangla (`argus_reply_translation`) with the English below it. The PC does the translation and the Bangla voice. |
| Screen mode | Uses this iPhone's own screen, never the camera: tap **Share screen**, pick **ARGUS Screen**, press Start Broadcast, then ask from any app. The broadcast (`ARGUSScreen/`, a ReplayKit extension) finds the PC on the network by itself. |
| Camera frames | Upright JPEG. Live: 1024 px every 800 ms. Assistive: every 500 ms (350 ms while guiding). Sign: 640 px at about 14 fps with timestamps (`slt_frame`). Screen mode sends none (unless the PC app is using this iPhone's camera). |
| Voice in | Apple speech recognition, on-device when the iPhone supports it. "Hey Argus" wakes it, then every phrase is a question until "goodbye". "Stop" interrupts ARGUS. |
| Voice out | Plays the server's `tts_audio` clips (Piper WAV or edge-tts MP3) in order, on the loudspeaker or Bluetooth. Echo cancellation is on so ARGUS doesn't hear itself. |
| Streaming replies | Shows `argus_reply_delta` text as it arrives. |
| OCR | "Read this" button, the OCR toggle, or a reading question ("what does this say", "how much money", "medicine") takes a sharp 1920 px photo and sends it with the question. |
| Hands-free (blind use) | On by default (Settings → Blind use). The app opens in Assistive mode with the back camera on and listening, and says out loud "ARGUS is ready", "connection lost, stop walking" and "going to sleep" (`StatusVoice.swift`: recordings in ARGUS's own voice, Bangla or English as chosen, in `ARGUS/StatusAudio/`, so only one voice is ever heard); a beep means it heard "Hey Argus". "Hey Argus ..." cuts in while ARGUS is talking. |
| Guide | Walking guidance for a blind user (`guide` on/off). Warnings show in orange with a haptic buzz. While guiding, pictures go every 350 ms for the PC's fast obstacle warnings, and `audio_state` tells the PC when an answer is playing so calm updates wait. |
| Finding things | "Where is the door?", "ফ্যানের সুইচটা কোথায়?": ARGUS says where it is and keeps guiding until it is within reach or you say "found it" / "পেয়েছি". |
| Torch, camera, other apps | "Torch on" / "টর্চ জ্বালাও" / "torch jalao" and "camera off" work even without "Hey Argus" and while ARGUS talks; "open WhatsApp" / "ইউটিউব খোলো". iOS lets apps open others only through their links, so common apps work (WhatsApp, YouTube, Facebook, Messenger, Instagram, Telegram, Gmail, Maps, Messages, Mail, Music, Spotify, Chrome, Calendar, Photos); Siri opens the rest. |
| Sign language | Live caption, English translation, signing status, language picker (German now, Bangla when ready), Translate now and Clear. |
| Metrics | VRAM, GPU temperature and last reply latency from the server. |
| Finding the PC | Lists ARGUS PCs on the same network by itself (Bonjour, `_argus._tcp`), scans the QR code from the PC app's **Connect phone** panel, or takes a typed address. It remembers the PC and follows it when its IP address changes. |

## Build it without a Mac

The GitHub Action in `.github/workflows/ios.yml` builds the app on a GitHub-hosted Mac on every push that touches `ios/`.

1. On GitHub, open the repo, go to **Actions**, then **iOS app**, and open the latest green run (or press **Run workflow**).
2. Download the artifact **ARGUS-iPhone-ipa** and unzip it. You get `ARGUS-unsigned.ipa`.

## Install it from Windows with Sideloadly

You need a free Apple ID; a paid developer account is not required.

1. Install **iTunes** (the version from apple.com, not the Microsoft Store one) and **Sideloadly** (sideloadly.io).
2. Plug the iPhone in with a cable, unlock it and tap **Trust**.
3. Open Sideloadly, drag `ARGUS-unsigned.ipa` in, type your Apple ID and press **Start**.
4. On the iPhone: **Settings > General > VPN & Device Management**, tap your Apple ID and trust it.
5. iOS 16 or newer: **Settings > Privacy & Security > Developer Mode**, turn it on, and let the phone restart.

With a free Apple ID the app stops opening after 7 days. Run Sideloadly again to refresh it (your settings are kept).

## Use it

1. Start ARGUS on the PC (`ARGUS.bat` or the desktop app). Allow it through Windows Firewall on **private** networks.
2. Put the iPhone and the PC on the same Wi-Fi, or connect the PC to the iPhone's hotspot.
3. Open the app and allow Local Network when iOS asks. With one ARGUS PC on the network it connects by itself.
4. Otherwise tap the gear and pick the PC under **PCs on this network**, or:
   - press **Connect phone** in the PC app, tap **Scan QR code** on the phone and point it at the code
     (the iPhone's own Camera app also works: it opens ARGUS from the code), or
   - type the address shown in that panel (for example `192.168.1.10`; the app fills in `ws://…:8000/ws`).
5. Allow Camera, Microphone and Speech Recognition when iOS asks. If you tapped "Don't Allow" for Local Network, turn it on in **Settings > ARGUS**.

## With a Mac instead

```
brew install xcodegen
cd ios && xcodegen generate && open ARGUS.xcodeproj
```

Pick your Apple ID under Signing & Capabilities, choose the iPhone and press Run.

## Files

- `ARGUS/ArgusViewModel.swift`: app state, server events, voice flow, prompts and OCR photos
- `ARGUS/ArgusSocket.swift`: WebSocket with auto-reconnect, several addresses per PC, and frame dropping when the link is busy
- `ARGUS/ServerFinder.swift`: finds ARGUS PCs on the network and reads pairing links (`argus://connect?h=…&p=8000&n=…`)
- `ARGUS/CameraManager.swift`: camera preview, frame encoding, sharp photos, QR code reading
- `ARGUS/SpeechListener.swift`: continuous speech recognition and the audio session
- `ARGUS/ReplyAudioPlayer.swift`: plays reply audio in order
- `ARGUS/Commands.swift`: wake word, stop, sleep and reading-question rules (same as Android)
- `ARGUS/ContentView.swift`: the UI and the settings screen
- `ARGUSScreen/SampleHandler.swift`: the ARGUS Screen broadcast for Screen mode
- `project.yml`: XcodeGen project spec (the Xcode project is generated, not committed)

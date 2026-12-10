# A.R.G.U.S. for Android

The Android twin of the iPhone app (same screens, same buttons, same behaviour). The phone is only
the front end: it sends your voice and pictures to the ARGUS PC on the same network and shows and
speaks the answers. Every model runs on the PC (`src/allnew.py` in Project_A-R-G-U-S).

## Get the APK without Android Studio

The GitHub Action `.github/workflows/android.yml` builds the app on every push that touches `app/`.

1. On GitHub open the repo, **Actions**, **Android app**, and the latest green run (or press **Run workflow**).
2. Download the artifact **ARGUS-Android-apk** and unzip it: you get `ARGUS-android.apk`.
3. Copy it to the phone and open it. Allow "Install unknown apps" for the Files app or browser when Android asks.

With Android Studio instead: open this folder and press Run.

## What it does

| Feature | How |
|---|---|
| Modes: Screen, Live, Assistive, Sign | Chips at the top. Voice commands like "assistive mode" work too |
| Cameras | **Back**, **Front** or **Head-mount**. Head-mount is the USB camera worn on the head and plugged into the PC; the phone shows its picture live and ARGUS answers from it |
| Language | **Bangla by default.** The **বাং / EN** buttons at the top (or Settings → Language, or say "speak English" / "বাংলায় বলো") switch the whole app. With Bangla, every mode speaks Bangla and listens in Bangla (`bn-BD` speech recognition, needs internet): say "Hey Argus" (also heard as হেই আর্গাস, আগাস, agus, augus, arigus), ask in Bangla, or say "পথ দেখাও", "থামো", "গাইড বন্ধ করো". With English, everything is English. The chat shows the Bangla with the English below it. The PC does the translation and the Bangla voice |
| Screen mode | Uses this phone's own screen, never the camera. Tap **Share screen**, allow it, then open any app and ask "Hey Argus, what's on my screen?" ARGUS keeps listening while you are in other apps; stop from the notification or the app |
| Voice | "Hey Argus" wakes it, then every phrase is a question until "goodbye". "Stop" interrupts ARGUS |
| Replies | Streamed text, reply audio played sentence by sentence |
| OCR | "Read this" button, the OCR toggle, or a reading question takes a sharp 1920 px photo |
| Hands-free (blind use) | On by default (Settings → Blind use). The app opens in Assistive mode with the back camera on and listening, and says out loud "ARGUS is ready", "connection lost, stop walking" and "going to sleep"; a beep means it heard "Hey Argus". "Hey Argus ..." cuts in while ARGUS is talking |
| Guide | Walking guidance for a blind user ("guide me" / "পথ দেখাও"); warnings show in orange with a buzz. While guiding, pictures go every 350 ms for the PC's fast obstacle warnings, and the phone tells the PC when it is playing an answer so calm updates wait |
| Finding things | "Where is the door?", "ফ্যানের সুইচটা কোথায়?", "find my glass of water": ARGUS says where it is and keeps guiding until it is within reach or you say "found it" / "পেয়েছি". The status line shows "Finding door" |
| Torch, camera, other apps | "Torch on" / "টর্চ জ্বালাও", "camera off", "open WhatsApp" / "ইউটিউব খোলো" (any installed app, matched by how its name sounds) |
| Sign language | Caption, English translation, language picker, Translate now and Clear |
| Finding the PC | Lists ARGUS PCs on the network by itself, scans the PC app's QR code, or takes a typed address |

When the PC app picks **Phone** as its camera, this phone's camera turns on for the PC as well.

## Files (`app/src/main/java/com/argus/assistant/`)

- `ArgusModel.kt`: app state, server events, voice flow, cameras, prompts and OCR photos
- `ArgusSocket.kt`: WebSocket with auto-reconnect over several PC addresses, frame dropping when busy
- `ServerFinder.kt`: finds ARGUS PCs (Bonjour `_argus._tcp`) and reads pairing links
- `CameraController.kt`: CameraX back/front camera, frame encoding, sharp photos, QR codes
- `ScreenShareService.kt`: Screen mode screen sharing (MediaProjection)
- `SpeechListener.kt`, `ReplyAudioPlayer.kt`, `Commands.kt`: voice in, voice out, wake/stop/sleep, torch and open-app words
- `StatusVoice.kt`: status sentences (hands-free) as recordings in ARGUS's own voice (`assets/status/bn|en/`, made with the PC repo's `tools/make_status_voice.py`), and beeps; `AppLauncher.kt`: opens other apps by name
- `ui/ArgusScreen.kt`, `ui/SettingsDialog.kt`, `ui/ArgusIcons.kt`: the screens

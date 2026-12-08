# AR Camera Translator: iPhone version

A native Swift/SwiftUI port of the Android app (`com.artranslator.lite`) with the same features and settings:
live AR translation over the camera, offline translation (EN / AR / UR / HI / BN), photo mode, scan frame,
4 image filters, power modes, Smart-Wake, text-to-speech, history, and a UI in 5 languages (with RTL for Arabic and Urdu).

## How to run it (needs a Mac)

1. Install **Xcode** (from the App Store) and **Homebrew** (https://brew.sh).
2. In Terminal, inside this folder:
   ```bash
   ./setup.sh
   ```
   This installs XcodeGen and CocoaPods, creates the Xcode project, and opens `ARTranslator.xcworkspace`.
3. In Xcode: select the **ARTranslator** target, then **Signing & Capabilities**, then choose your **Team** (a free Apple ID works for testing on your own phone).
4. Connect your iPhone, select it at the top, then press ▶️ Run.
   > A real iPhone is required: the simulator has no camera, and ML Kit doesn't support the arm64 simulator.

To publish on the App Store you need an Apple Developer account ($99/year).

## How the Android parts map to iPhone

| Android | iPhone |
|---|---|
| CameraX | AVFoundation (`Camera/CameraController.swift`) |
| ML Kit Translate | ML Kit Translate for iOS (same models) |
| ML Kit Latin OCR | Apple Vision |
| Tesseract (AR/UR/HI/BN), downloaded per language | Apple Vision for Arabic and Urdu, ML Kit Devanagari for Hindi. Nothing to download. |
| Android TextToSpeech | AVSpeechSynthesizer |
| SharedPreferences | UserDefaults (same keys) |
| `strings.xml` ×5 | `Localizable.strings` ×5 (converted automatically) |
| ArOverlayView / RoiOverlayView | Ported to UIKit with the same animation and tracking logic |
| TextPipeline / TranslationCache / ConfigRepository | Ported line by line; same `shared_config.json` and `phrasebook.json` |

## Known differences from Android

- **Reading Bengali text from the camera**: iPhone has no built-in Bengali text recognition. Translating *into*
  Bengali works normally; only reading Bengali from the camera is unavailable, and the app shows a clear message.
- **Urdu**: read with Apple's Arabic model (same script). It works well on clear text; Tesseract may be more accurate on some fonts.
- **Arabic reading** needs an iOS version whose Vision framework supports Arabic. If it doesn't, the app says so instead of failing.
- Changing the interface language takes effect immediately inside the app, as on Android.

## Install without a Mac (free, Sideloadly)

1. Download `ARTranslator.ipa` from the **latest** release:
   https://github.com/ro7al5ial-rgb/camera-translater-iso/releases/tag/latest
2. On a Windows PC, install **iTunes** and **iCloud** (the versions from apple.com, not the Microsoft Store), then **Sideloadly** (https://sideloadly.io).
3. Connect the iPhone by cable, drag the `.ipa` into Sideloadly, enter your Apple ID, and press **Start**.
4. On the iPhone: **Settings › General › VPN & Device Management**, then trust your Apple ID.
   On iOS 16+ also turn on **Settings › Privacy & Security › Developer Mode** and restart.
5. With a free Apple ID the app stops after 7 days: reinstall it the same way, or turn on Sideloadly's automatic refresh.

## Automatic build check (if you don't have a Mac)

If you push this folder to a GitHub repository, `.github/workflows/ios-build.yml` builds the app on a GitHub
macOS machine and shows whether it compiles. To install on a phone you still need signing (a Mac, or a service such as Codemagic).

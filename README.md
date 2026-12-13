# Tuneo

Music player for iOS 15+ (arm64), written in SwiftUI. Built to be installed with TrollStore.

Features: library (songs / albums / artists), playlists, 10-band equalizer, background playback,
lock-screen controls, import from Files, download from direct link, and file sharing via Finder / Files app.

## Build the IPA (no Mac needed)
1. Create a new GitHub repository and upload everything in this folder (keep the `.github` folder).
2. Open the **Actions** tab → **Build IPA** → **Run workflow**.
3. When it finishes, download the **Tuneo-ipa** artifact, unzip it to get `Tuneo.ipa`.
4. Send `Tuneo.ipa` to the iPhone and open it with TrollStore → Install.

## Build on a Mac
    brew install xcodegen && xcodegen generate
    xcodebuild -project Tuneo.xcodeproj -scheme Tuneo -configuration Release -sdk iphoneos \
      -derivedDataPath build CODE_SIGNING_ALLOWED=NO
    mkdir Payload && cp -R build/Build/Products/Release-iphoneos/Tuneo.app Payload/ && zip -qry Tuneo.ipa Payload

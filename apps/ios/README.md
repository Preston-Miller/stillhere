# Stillhere for iPhone

The same UI as the Mac and Windows apps (`packages/ui`), shown full screen in a WKWebView. iOS can't run the Python
server or Ollama, so Swift stands in for `apps/desktop/server` inside the app process. There is no local network server.

## How it fits together

| File | Role |
|---|---|
| `Stillhere/StillhereApp.swift` | App entry, web view, background-download wake-ups, and the device word the page uses ("this phone") |
| `Stillhere/SchemeHandler.swift` | Serves `stillhere://app/...`: bundle files from `web/`, library documents at `/files/`, and `/api/*` and `/tiles/*` to the router. Streams NDJSON for chat |
| `Stillhere/Location.swift` | My location is the live GPS while the app is on screen ("While using" permission only): writes location.json for the chat and moves the map's blue dot. No "Set location" on the phone. Also the compass: heading cone, heading-up map, arrows to places, magnetic bearings in Measure |
| `Stillhere/Voice.swift` | Ask out loud and hear answers. Listening is Apple's on-device transcriber (SpeechAnalyzer, iOS 26+); its English model is a one-time system download (a few hundred MB, shared with dictation), fetched at launch. Answers asked out loud are read aloud sentence by sentence with the built-in voices |
| `Stillhere/PinFiles.swift` | Pins as GPX: Share opens the share sheet (AirDrop, Messages, Files); a `.gpx` opened from those comes into the map's importer. `Info.plist` (merged with the generated keys) registers the file type |
| `Stillhere/Router.swift` | The server's routes: chats, pins, location, setup, chat, Sources, maps, place search |
| `StillhereAI/` | Swift package, testable on a Mac. Everything the desktop server does in Python |
| `copy_resources.sh` | Build phase: copies `packages/ui` → `web/`, `Final_Sources` + `library.sqlite` → `library/`, and `apps/desktop/MAPS_URL` into the bundle |

`StillhereAI` sources:

| File | Port of |
|---|---|
| `Engine.swift` | Ollama: runs Qwen 3.5 4B (chat) and Qwen3-Embedding 0.6B (search) with MLX |
| `Library.swift` | `library.py`: hybrid keyword + vector search over `library.sqlite` |
| `Chat.swift` | `server.py`'s `/api/chat`: prompt, citations, loop guard, dose rows |
| `Prompts.swift` | Generated from `server.py` by `make_prompts.py`. Rerun it after changing the desktop prompts |
| `ModelStore.swift` | `firstrun.py`: downloads the two models (~3.7 GB) in the background from our R2 copies of pinned Hugging Face commits |
| `Maps.swift` | `maps.py`: PMTiles reader, place search, state downloads from R2 (background, resumable, SHA-256 checked) |
| `MapContext.swift` | `mapctx.py`: location, pins and nearby places as [M] items for the chat |
| `AIService.swift` | Ties them together for the router |

User data lives in the app's Application Support/Stillhere (chats/, pins.json, location.json, models/, maps/), in the
same formats as the desktop app. models/ and maps/ are excluded from iCloud backup.

## Status

- **Works on an iPhone (iPhone 17, iOS 26.2):** model download, chat with library citations. About 6 s before the
  first word, then about 20 tokens a second, with the phone's trimmed excerpts (3 sources, 2 passages each).
- **Works in the Simulator, not yet tried on a phone:** offline maps (download a state, view, search, map context in
  chat) live GPS for My location (`xcrun simctl location <UDID> set <lat>,<lon>` to move it) and the compass (the
  Simulator has none: launch with `SIMCTL_CHILD_STILLHERE_FAKE_HEADING=1 xcrun simctl launch <UDID> com.stillhereoffline.ios`
  for a slowly turning fake one).
- **Simulator limit:** MLX needs a real GPU, so the AI only runs on a device; the Simulator shows an error instead. The
  Simulator has no on-device speech transcriber either, so the mic button only appears on a phone.
- **Not on the phone:** adding your own documents (hidden), videos.

## Build and run

Needs full Xcode (not just the command-line tools) and its Metal toolchain (`xcodebuild -downloadComponent MetalToolchain`).
Team `VKPHQN7W3S`, bundle id `com.stillhereoffline.ios` (`com.stillhere.ios` belongs to another team).

```bash
xcodebuild -project apps/ios/Stillhere.xcodeproj -scheme Stillhere -destination 'id=<device UDID>' -allowProvisioningUpdates build
xcrun devicectl device install app --device <device UDID> <DerivedData>/Build/Products/Debug-iphoneos/Stillhere.app
```

A new phone needs Developer Mode on (the switch appears in Settings → Privacy & Security after Xcode first tries to use
it) and `-allowProvisioningDeviceRegistration` on its first build.

Read a phone's saved chats (answers and timing stats):

```bash
xcrun devicectl device copy from --device <UDID> --domain-type appDataContainer --domain-identifier com.stillhereoffline.ios --source "Library/Application Support/Stillhere/chats" --destination /tmp/phone-chats
```

## Test on a Mac

From `apps/ios/StillhereAI` (use `--scratch-path` outside the repo to keep `.build` out of it):

```bash
swift build -c release --scratch-path /tmp/stillhere-spm
/tmp/stillhere-spm/release/ai-check <models folder with chat/ and embed/> ../../../packages/library/library.sqlite "How do I purify cloudy water?"
/tmp/stillhere-spm/release/map-check <empty folder> DC
```

`ai-check` compares embeddings with the desktop index, searches, and streams an answer. `map-check` downloads a state,
reads a tile, searches places and prints the chat map context.

## Models on R2

The phone downloads the models from `models/<name>/<revision>/` in the public maps bucket: mlx-community's MLX
conversions copied unchanged (checked against Hugging Face's SHA-256s), plus Qwen's Apache 2.0 `LICENSE` and a
`NOTICE.txt` naming the source. To move to a new model version, download it, upload it to a new revision folder and
update `ModelStore.swift` (file names and sizes):

```bash
node --env-file=tools/release/r2.env tools/release/r2-upload.mjs models <folder> qwen3.5-4b-4bit/<first 8 of commit>
```

## Next

1. Test voice on the phone: the first mic tap may download the speech model; ask out loud, hear the answer, tap Stop reading.
2. Test maps, GPS and the compass on the phone (download your state, ask "where's the nearest hospital?", walk with
   heading-up on, check a Measure bearing against a real compass).
3. App Store: how phone buyers pay (App Store purchase, not Stripe), privacy strings, App Review notes for medical content.

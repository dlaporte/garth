# Qwensai

On-device chat app for iPhone built around one model: **Ternary Bonsai 2.5 27B** (PrismML, `PTQ1_0` GGUF),
run through PrismML's llama.cpp XCFramework with Metal. Nothing leaves the phone unless the web tools are switched on.

## Layout
- `Sources/Core/` – Foundation-only engine layer, shared with the Mac harness: `LlamaEngine` (llama C API, append-only
  memory, system-prompt state cache, vision via mtmd), `PromptRenderer` (the model's chat template + output parser),
  `ToolCatalog`, `ChatCore`.
- `Sources/App/` – `EngineService` (serial queue, load/warm, mock engine for the simulator), `ChatSession` (send, tool loop,
  context trimming), `AppData` (settings, personas, memories, JSON chat store), app entry + Shortcuts.
- `Sources/Tools/` – Calendar, Reminders, Contacts, Photos, location, Image Playground, memory, web.
- `Sources/Voice/` – dictation and spoken replies.  `Sources/Views/` – SwiftUI screens.
- `Harness/` – Mac command-line tests against the real model.  `UITests/` – simulator smoke tests (mock engine).
- `Tools/icon.swift` – draws the app icon.
- Not in git: `vendor/` (XCFramework), `model/` (GGUF files), `build*/`, `snapshots/`.

## Dependencies (not in git)
    mkdir -p vendor model
    curl -L -o vendor/xcf.zip https://github.com/PrismML-Eng/llama.cpp/releases/download/prism-b12178-03ec600/llama-prism-b12178-03ec600-xcframework.zip
    (cd vendor && unzip -q xcf.zip)        # gives vendor/build-apple/llama.xcframework
    B=https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-GGUF/resolve/main
    curl -L -o model/Ternary-Bonsai-2.5-27B-PTQ1_0.gguf $B/Ternary-Bonsai-2.5-27B-PTQ1_0.gguf          # 6.0 GB
    curl -L -o model/Ternary-Bonsai-2.5-27B-mmproj-Q8_0.gguf $B/Ternary-Bonsai-2.5-27B-mmproj-Q8_0.gguf  # 630 MB, vision

Needs Xcode 27 and `xcodegen`. Set your own `DEVELOPMENT_TEAM` and bundle identifier in `project.yml`.

## Build and install
    xcodegen generate
    xcodebuild -project Qwensai.xcodeproj -scheme Qwensai -destination 'id=<DEVICE-UDID>' -derivedDataPath build -allowProvisioningUpdates build
    xcrun devicectl device install app --device <DEVICE-UDID> build/Build/Products/Debug-iphoneos/Qwensai.app

Model files live in the app's Documents folder (Files > On My iPhone > Qwensai). Copy them with
`xcrun devicectl device copy to --domain-type appDataContainer --domain-identifier local.bonsai.x7k2q ...`
or download them in the app (Settings > Model).

## Tests
    # engine + template + tools against the real model on the Mac (chat | speed | tools | apptools | vision <jpg>)
    F=vendor/build-apple/llama.xcframework/macos-arm64_x86_64
    swiftc -O -F $F -framework llama -Xlinker -rpath -Xlinker $PWD/$F Sources/Core/*.swift Harness/main.swift -o Harness/harness
    ./Harness/harness model/Ternary-Bonsai-2.5-27B-PTQ1_0.gguf - apptools

    # UI smoke tests in the simulator (mock engine)
    xcodebuild -project Qwensai.xcodeproj -scheme Qwensai -destination 'id=<SIMULATOR-UDID>' -derivedDataPath build-sim test

Launch-time test hooks (environment variables): `QWENSAI_ASK`, `QWENSAI_NCTX`, `QWENSAI_TOOLS=1`, `QWENSAI_TESTIMAGE=1`,
`QWENSAI_VERBOSE=1`, `QWENSAI_RESET=1`, `QWENSAI_SCREEN=settings`, `QWENSAI_MOCK_CTX=<chars>` (mock overflow),
`QWENSAI_RESTORE=1` (re-enable system-prompt state restore; it stalled on the iPhone on 2026-11-25, cause unknown, so it is off by default).

## Things worth knowing
- 48 of the model's 64 layers keep recurrent state, so memory cannot be rewound. The engine only appends; regenerate,
  edit and trimming clear and re-read the conversation.
- Reading is ~36 tokens/s on an iPhone 18 Pro Max and writing ~11 tokens/s. The system prompt (tools + persona, ~850 tokens)
  is read once and its state cached on disk (~200 MB per variant, newest three kept).
- iOS limits: 6,144 MB per app (mmap'd weights are not counted) and an ~8 GB GPU working set (weights are counted).
  Full-precision attention cache fits up to 32K context; 64K uses a 4-bit cache.

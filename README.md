# Garth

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
    xcodebuild -project Garth.xcodeproj -scheme Garth -destination 'id=<DEVICE-UDID>' -derivedDataPath build -allowProvisioningUpdates build
    xcrun devicectl device install app --device <DEVICE-UDID> build/Build/Products/Debug-iphoneos/Garth.app

Model files live in the app's Documents folder (Files > On My iPhone > Garth). Copy them with
`xcrun devicectl device copy to --domain-type appDataContainer --domain-identifier local.bonsai.x7k2q ...`
or download them in the app (Settings > Model).

## Tests
    # engine + template + tools against the real model on the Mac (chat | speed | tools | apptools | vision <jpg>)
    F=vendor/build-apple/llama.xcframework/macos-arm64_x86_64
    swiftc -O -F $F -framework llama -Xlinker -rpath -Xlinker $PWD/$F -import-objc-header Runtime/garth_chat.h -L vendor/garthchat/macos -lgarthchat -lc++ Sources/Core/*.swift Harness/main.swift -o Harness/harness
    ./Harness/harness model/Ternary-Bonsai-2.5-27B-PTQ1_0.gguf - apptools
    ./Harness/harness <any-model.gguf> - tchat      # a model's own chat template: tchat | ttools (TOOLSET=full|reduced uses the app's tool list)
    # chat-server support against a local stub (build line is at the top of Harness/servertest.swift)
    python3 Harness/stubserver.py 8177 &  /tmp/servertest

    # UI smoke tests in the simulator (mock engine)
    xcodebuild -project Garth.xcodeproj -scheme Garth -destination 'id=<SIMULATOR-UDID>' -derivedDataPath build-sim test

Launch-time test hooks (environment variables): `GARTH_ASK`, `GARTH_NCTX`, `GARTH_TOOLS=1`, `GARTH_TESTIMAGE=1`,
`GARTH_VERBOSE=1`, `GARTH_RESET=1`, `GARTH_SCREEN=settings`, `GARTH_MOCK_CTX=<chars>` (mock overflow),
`GARTH_RESTORE=0` (turn off the saved system-prompt snapshot, which is on by default).

## Things worth knowing
- 48 of the model's 64 layers keep recurrent state, so memory cannot be rewound. The engine only appends; regenerate,
  edit and trimming clear and re-read the conversation.
- Reading is ~36 tokens/s on an iPhone 18 Pro Max and writing ~11 tokens/s. The system prompt (tools + persona, ~850 tokens)
  is read once and its state cached on disk (~200 MB per variant, newest three kept).
- iOS limits: 6,144 MB per app (mmap'd weights are not counted) and an ~8 GB GPU working set (weights are counted).
  Full-precision attention cache fits up to 32K context; 64K uses a 4-bit cache.

## Multiple models

- Any GGUF chat model can be added from Models (Discover, a Hugging Face link, or a file). Its chat template is read
  from the file and rendered/parsed by llama.cpp's own template engine through `Runtime/garth_chat.{h,cpp}`, so a new
  model needs no app change. `Runtime/build.sh` compiles that bridge against the pinned llama.cpp source into
  `vendor/garthchat/` (run it once before building; no cmake needed). A new model *architecture* needs a newer
  XCFramework: bump the tag in `build.sh` and the download above together.
- Bonsai 2.5 keeps its hand-tuned renderer and saved system-prompt snapshot (`ModelRef.Format.bonsai`).
- Apple's on-device model (FoundationModels) appears automatically where available; Apple Private Cloud is opt-in.
- `ModelProfile` entries (see `ModelLibrary.builtInProfiles`) override sampling, stops, template or capabilities per model.
- Each installed model has options (the slider button in Models): a shorter tool list, on by default for models under
  8B parameters, and its own context window. Bonsai always uses the full list and the window in Settings.
- A chat server (any OpenAI-compatible endpoint: llama-server, Ollama, LM Studio) can be added under "Off this iPhone".
  `Core/ServerEngine.swift` streams `/chat/completions`; the API key lives in the keychain. Text only, opt-in, never
  chosen automatically. Plain http is allowed for local-network addresses only (`NSAllowsLocalNetworking`).
- Chats never leave the phone unless you pick an off-phone model, which the model menu marks with a cloud. Discover and
  downloads contact huggingface.co; Apple Private Cloud sends that chat to Apple; a server gets the whole
  chat it is used for: messages, the system prompt with saved memories, and tool results.

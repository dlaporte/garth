# Garth

On-device chat app for iPhone. Its main model is **Ternary Bonsai 2.5 27B** (PrismML, `PTQ1_0` GGUF), run through
PrismML's llama.cpp XCFramework with Metal; any other GGUF chat model and Apple's on-device model work too.
Chats never leave the phone. The network is used only to download models from Hugging Face and, when they are
switched on, by the web tools (see "Local only" below).

## Layout
- `Sources/Core/` – Foundation-only engine layer, shared with the Mac harness: `LlamaEngine` (llama C API, append-only
  memory, system-prompt state cache, vision via mtmd), `PromptRenderer` (the model's chat template + output parser),
  `ToolCatalog`, `ChatCore`.
- `Sources/App/` – `EngineService` (serial queue, load/warm, mock engine for the simulator), `ChatSession` (send, tool loop,
  context trimming), `AppData` (settings, instructions, memories, JSON chat store), app entry + Shortcuts.
- `Sources/Tools/` – Calendar, Reminders, Contacts, Photos, location, Image Playground, memory, web, earlier-chat
  search, calculator, alarms, Shortcuts, message drafts, music, device status. Home and Health are built only with
  the `HOMEHEALTH` flag (`project.yml`).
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
`xcrun devicectl device copy to --domain-type appDataContainer --domain-identifier org.davidlaporte.garth ...`
or download them in the app (the model menu > Models…).

## Tests
    # engine + template + tools against the real model on the Mac (chat | speed | tools | apptools | vision <jpg>)
    F=vendor/build-apple/llama.xcframework/macos-arm64_x86_64
    swiftc -O -F $F -framework llama -Xlinker -rpath -Xlinker $PWD/$F -import-objc-header Runtime/garth_chat.h -L vendor/garthchat/macos -lgarthchat -lc++ Sources/Core/*.swift Harness/main.swift -o Harness/harness
    ./Harness/harness model/Ternary-Bonsai-2.5-27B-PTQ1_0.gguf - apptools
    ./Harness/harness <any-model.gguf> - tchat      # a model's own chat template: tchat | ttools (TOOLSET=full|reduced uses the app's tool list)

    # UI smoke tests in the simulator (mock engine)
    xcodebuild -project Garth.xcodeproj -scheme Garth -destination 'id=<SIMULATOR-UDID>' -derivedDataPath build-sim test

    # download-side code, calculator and tool-call parsing (needs the network, not the llama framework); run from the repo root
    # build line is at the top of Harness/coretest.swift

Launch-time test hooks (environment variables):
- `GARTH_ASK=<text>` sends a first message; `GARTH_SWITCH=<model>` then switches model and sends "Hi".
- `GARTH_MODEL=<substring>` picks the model; `GARTH_NCTX=<tokens>` forces a context window; `GARTH_TOOLS=1`, `GARTH_TESTIMAGE=1`.
- `GARTH_SCREEN=drawer|settings|models|discover` opens a screen.
- `GARTH_DOWNLOAD=<repo>`, `GARTH_DELETE_MODEL=<substring>`, `GARTH_DELETE_CHATS=<title prefixes, | separated>`, `GARTH_RESET=1`.
- Simulator: the engine is a mock unless `GARTH_REAL=1` (add `GARTH_GPU=0`; the simulator's GPU computes garbage).
  `GARTH_MOCK_CTX=<chars>` makes the mock overflow. On a phone, `GARTH_MOCK=1` forces the mock.
- `GARTH_VERBOSE=1`, `GARTH_TRACE=1` (log shrinking streamed text), `GARTH_RESTORE=0` (turn off the saved
  system-prompt snapshot, which is on by default).

## Things worth knowing
- 48 of the model's 64 layers keep recurrent state, so memory cannot be rewound. The engine only appends; regenerate,
  edit and trimming clear and re-read the conversation.
- Reading is ~36 tokens/s on an iPhone 18 Pro Max and writing ~11 tokens/s. The system prompt (tools + instructions, ~850 tokens)
  is read once and its state cached on disk (~200 MB per variant, newest three kept).
- iOS limits: 6,144 MB per app (mmap'd weights are not counted) and an ~8 GB GPU working set (weights are counted).
  The context window is capped at 16K: larger ones got the app closed by iOS, because the weights are wired GPU memory.
  At 16K Bonsai uses a 4-bit attention cache; other models always keep a full-precision one (4-bit garbled them).

## Multiple models

- Any GGUF chat model can be added from Models (Discover, a Hugging Face link, or a file). Its chat template is read
  from the file and rendered/parsed by llama.cpp's own template engine through `Runtime/garth_chat.{h,cpp}`, so a new
  model needs no app change. `Runtime/build.sh` compiles that bridge against the pinned llama.cpp source into
  `vendor/garthchat/` (run it once before building; no cmake needed). A new model *architecture* needs a newer
  XCFramework: bump the tag in `build.sh` and the download above together.
- Bonsai 2.5 keeps its hand-tuned renderer and saved system-prompt snapshot (`ModelRef.Format.bonsai`).
- Apple's on-device model (FoundationModels) appears automatically where available.
- `ModelProfile` entries (see `ModelLibrary.builtInProfiles`) override sampling, stops, template or capabilities per model.
- Each installed model has options (the slider button in Models):
  - Temperature, top-p, top-k and repeat penalty. They start from the publisher's recommendation, fetched once from
    Hugging Face: the GGUF repo's `params` file, else `generation_config.json` of the model it was converted from
    (`HFClient.recommendedSampling`), else another popular conversion of the same model that has a `params` file. File imports have none and use Garth's defaults.
  - Context window. "Automatic" is the largest of 4K/8K/16K that fits the phone's memory with that model
    (`FitEstimator`); there is no global context setting.
  - A shorter tool list, on by default for models under 8B parameters. Bonsai always uses the full list.
  Only the maximum reply length is global (Settings).
- Local only: there is no cloud or server model. Chats stay on the phone. The only network use is Discover and
  downloads (huggingface.co, including the titling model), the optional model-fixes list in Settings, and the web
  tools when they are switched on. Pages the model writes (Canvas) get no network unless the web tools are on.
- A `garth://ask?q=…` link opens a new chat with the question in the message box; it is not sent for you.
- Stop is per chat (`CancelToken`): it holds while a request waits in the engine queue, and a stopped or cut-off
  reply never runs a half-written tool call.
- Chat titles come from a small model (SmolLM2 360M, Q8, about 370 MB) that the app downloads once and keeps
  loaded on the CPU (`Sources/Core/TitleEngine.swift`, `Sources/App/Titler.swift`). Until it is there, chats keep
  their first words as the title and Settings flags it. Test titles on the Mac with
  `Harness/titletest.swift` (build like the harness, with `-parse-as-library` and that file instead of `main.swift`).

# Garth

A private AI chat app for iPhone that runs open-weight models on the device.
**[Garth AI on the App Store](https://apps.apple.com/us/app/garth-ai/id6840178415)**

Garth runs GGUF chat models through llama.cpp with Metal, and Apple's on-device model where the iPhone offers it.
There is no account and no server: chats stay on the phone. The network is used only to find and download models
from Hugging Face and, when they are switched on, by the web tools (see "Local only" below).

## Which models run

Any GGUF chat model can be added from Models: from Discover, from a Hugging Face link, or as a file. Three things
decide whether it runs:

- **Its architecture** must be one the bundled llama.cpp build knows (`ModelCatalog.architectures`). Others are
  marked "Won't run".
- **It needs a chat template** in the file. The template is rendered and parsed by llama.cpp's own template engine,
  so a new model needs no app change.
- **It has to fit the phone's memory.** `FitEstimator` predicts this from the file's header before download;
  Discover ranks by fit and hides what will not run, and a model that is certain not to fit is not loaded.

The files that have been tested in the app, on an iPhone, are listed in `ModelCatalog.verified` and marked
"Verified" in Discover: 18 at the moment, from 1B models (Gemma 3, LFM2) through Qwen3, Llama 3.2, Phi-4 mini,
Granite, Ministral, Nemotron and the Ternary Bonsai family. Everything else is shown as "Untested".

Ternary Bonsai 2.5 27B (PrismML) is the model the app was first built around and is still the one model with
special handling: a hand-tuned prompt renderer, and a 4-bit attention cache at 16K context
(`ModelRef.Format.bonsai`). This is why the app builds against PrismML's llama.cpp fork.

## Layout
- `Sources/Core/` – Foundation-only engine layer, shared with the Mac harness: `LlamaEngine` (llama C API, append-only
  memory, system-prompt state cache, vision via mtmd), `ChatTemplate` (a model's own template, through the
  `Runtime/` bridge), `PromptRenderer` (Bonsai's renderer and output parser), `TitleEngine`, `ToolCatalog`,
  `ChatCore`, and the download side: `HFClient`, `GGUFHeader`, `FitEstimator`, `ModelCatalog`, `ModelRef`.
- `Sources/App/` – `EngineService` (serial queue, load, context windows, mock engine for the simulator),
  `ModelLibrary` (installed models and per-model fixes), `Downloader`, `AppleEngine` (Apple's on-device model),
  `ChatSession` (send, tool loop, context trimming and compaction), `Titler`, `AppData` (settings, instructions,
  memories, JSON chat store), app entry + Shortcuts.
- `Sources/Tools/` – Calendar, Reminders, Contacts, Photos, location, Image Playground, memory, web search, page
  reading and weather, earlier-chat search, calculator, unit and date maths, alarms, Shortcuts, message drafts,
  music, device status, clipboard. Home and Health are built only with the `HOMEHEALTH` flag (`project.yml`).
- `Sources/Voice/` – dictation and spoken replies.  `Sources/Views/` – SwiftUI screens.
- `Runtime/` – C bridge to llama.cpp's chat-template engine (`garth_chat.{h,cpp}`) and the script that builds it.
- `Harness/` – Mac command-line tests.  `UITests/` – simulator tests (mock engine) and the App Store screenshots.
- `Tools/verify/` – runs candidate models through the app and records the results (see "Verifying a model").
  `Tools/icon.swift` draws the app icon.
- `AppStore/` – listing text and screenshots.
- Not in git: `vendor/` (XCFramework, llama.cpp source, bridge libraries), `model/` (GGUF files for the Mac tests),
  `build*/`, `snapshots/`.

## Setup
Needs Xcode 27 and `xcodegen`. The app targets iOS 18.0 and later.

    mkdir -p vendor
    curl -L -o vendor/xcf.zip https://github.com/PrismML-Eng/llama.cpp/releases/download/prism-b12178-03ec600/llama-prism-b12178-03ec600-xcframework.zip
    (cd vendor && unzip -q xcf.zip)        # gives vendor/build-apple/llama.xcframework
    Runtime/build.sh                       # clones the same llama.cpp tag and builds vendor/garthchat/ (no cmake)

In `project.yml`, replace `YOUR_TEAM_ID` with your own `DEVELOPMENT_TEAM` and change the bundle identifier
(`org.davidlaporte.garth`).

No model file is needed to build: models are downloaded in the app. The Mac harness tests take a GGUF file of your
choice, kept in `model/` by convention.

## Build and install
    xcodegen generate
    xcodebuild -project Garth.xcodeproj -scheme Garth -destination 'id=<DEVICE-UDID>' -derivedDataPath build -allowProvisioningUpdates build
    xcrun devicectl device install app --device <DEVICE-UDID> build/Build/Products/Debug-iphoneos/Garth.app

Model files live in the app's Documents folder (Files > On My iPhone > Garth). Download them in the app (the model
menu > Manage Models…), or copy them in with
`xcrun devicectl device copy to --domain-type appDataContainer --domain-identifier <bundle id> ...`.

## Tests
    # engine, templates and tools against a real model on the Mac
    F=vendor/build-apple/llama.xcframework/macos-arm64_x86_64
    swiftc -O -F $F -framework llama -Xlinker -rpath -Xlinker $PWD/$F -import-objc-header Runtime/garth_chat.h -L vendor/garthchat/macos -lgarthchat -lc++ Sources/Core/*.swift Harness/main.swift -o Harness/harness
    ./Harness/harness <model.gguf> <mmproj.gguf or -> <test> [image]

Harness tests: `tchat` and `ttools` use the model's own chat template and work with any model (`TOOLSET=full|reduced`
uses the app's tool list). `chat`, `speed`, `tools`, `apptools`, `vision`, `toolimage`, `warm` and `trace` use the
Bonsai renderer. `NCTX`, `NBATCH` and `KVQ4=1` (4-bit cache) set the load; `WEB=1` adds the web tools to `apptools`.

    # UI smoke tests in the simulator (mock engine)
    xcodebuild -project Garth.xcodeproj -scheme Garth -destination 'id=<SIMULATOR-UDID>' -derivedDataPath build-sim test

- `Harness/coretest.swift` – download-side code, calculator and tool-call parsing. Needs the network, not the llama
  framework; the build line is at the top of the file. Run it from the repo root.
- `Harness/titletest.swift` – chat titles from the titling model. Build like the harness, with `-parse-as-library`
  and that file instead of `main.swift`.
- `Runtime/build.sh test` – builds `vendor/garthchat/test_chat`, a check of the template bridge against a GGUF.
- `UITests/StoreScreenshots` runs only with `TEST_RUNNER_SHOTS_DIR=<folder>`; `UITests/GatingScreens` only with
  `TEST_RUNNER_GATING=1`, on an iPhone.

### Verifying a model
`Tools/verify/verify.py [--phone] [name filter]` takes each model in `Tools/verify/models.json` through the app:
load, a plain question, the calculator and unit converter, and a picture when the model has a vision file. It uses
the booted simulator (or `GARTH_SIM=<udid>`), or with `--phone` an unlocked iPhone (`GARTH_PHONE=<udid>`). Results
are appended to `Tools/verify/results-<where>.jsonl`; a file that passes on an iPhone is added by hand to
`ModelCatalog.verified`.

### Launch-time test hooks (environment variables)
- `GARTH_ASK=<text>` sends a first message; `GARTH_ASKS=<texts, | separated>` sends follow-ups; `GARTH_SWITCH=<model>` then
  switches model and sends "Hi".
- `GARTH_MODEL=<substring>` picks the model; `GARTH_NCTX=<tokens>` forces a context window; `GARTH_TOOLS=1`;
  `GARTH_THINK=off|low|medium|high`; `GARTH_TEMP=1` starts a temporary chat; `GARTH_TESTIMAGE=1` attaches a test picture.
- `GARTH_SCREEN=drawer|settings|models|discover` opens a screen; `GARTH_REPO=<repo>` opens one repository in Discover.
- `GARTH_DOWNLOAD=<repo>` (with `GARTH_DOWNLOAD_FILE=<file>` for a particular file), `GARTH_DELETE_MODEL=<substring>`,
  `GARTH_DELETE_CHATS=<title prefixes, | separated>`, `GARTH_RESET=1`.
- Simulator: the engine is a mock unless `GARTH_REAL=1` (add `GARTH_GPU=0`; the simulator's GPU computes garbage).
  `GARTH_MOCK_REPLY=<text>` scripts the mock's reply, `GARTH_MOCK_CTX=<chars>` makes it overflow and
  `GARTH_MOCK_MEM=<percent>` stages the memory gauge. On a phone, `GARTH_MOCK=1` forces the mock.
- Staged model states: `GARTH_CLOSED`, `GARTH_STALE`, `GARTH_LOADKILLED`, `GARTH_LOADGUARD` (see `ModelLibrary`).
- `GARTH_VERBOSE=1`, `GARTH_TRACE=1` (log raw streamed text), `GARTH_RESTORE=0` (turn off the saved system-prompt
  state), `GARTH_AWAKE=1` (keep the screen on for long runs).

## How models are handled
- **Prompt format.** A model's chat template is read from its file and rendered/parsed by llama.cpp's template engine
  through `Runtime/garth_chat.{h,cpp}`. Whether the model supports tools and thinking is read from the template when
  it first loads. A new model *architecture* needs a newer XCFramework: bump the tag in `Runtime/build.sh` and the
  download above together, and regenerate `ModelCatalog.architectures`.
- **Per-model fixes.** `ModelProfile` entries (`ModelLibrary.builtInProfiles`) override the format, template or
  capabilities of models that need it; two tested models are held to chat only this way. An optional https list in
  Settings can add more without an app update.
- **Sampling.** Temperature, top-p, top-k and repeat penalty are per model. They start from the publisher's
  recommendation, fetched once from Hugging Face: the GGUF repo's `params` file, else `generation_config.json` of the
  model it was converted from, else another conversion of the same model that has a `params` file
  (`HFClient.recommendedSampling`). File imports have none and use Garth's defaults.
- **Context window.** Per model; there is no global setting. "Recommended" is the largest of 4K/8K/16K that fits the
  phone's memory and the model's trained window. Larger windows, up to 256K, are offered only when the model was
  trained for them and they should fit. After a model has loaded once, what it really used replaces the estimate.
- **Tools.** Models under 8B parameters get a shorter tool list by default (calendar, reminders, location, maths and,
  if on, the web); this can be changed per model. Bonsai 2.5 always gets the full list.
- **Vision.** A model with a vision (mmproj) file can be asked about photos. A photo is refused when it would pass
  the memory limit.
- **Checks.** Downloads are checked against the checksum Hugging Face publishes, and a model is flagged when its
  publisher has since replaced the file.
- **Apple's on-device model** (FoundationModels) is listed automatically where the iPhone offers it, with no download.
- **Chat titles** come from a small model (SmolLM2 360M, Q8, about 390 MB) that the app downloads once and keeps
  loaded on the CPU (`Sources/Core/TitleEngine.swift`, `Sources/App/Titler.swift`). Until it is there, chats keep
  their first words as the title and Settings flags it.
- Only the maximum reply length, thinking mode and automatic compaction of long chats are global (Settings).

## Things worth knowing
- Local only: there is no cloud or server model. The only network use is Discover and downloads (huggingface.co,
  including the titling model and sampling recommendations), the optional model-fixes list in Settings, and the web
  tools when they are switched on (DuckDuckGo, Open-Meteo and pages the user asks about). Pages the model writes
  (Canvas) get no network unless the web tools are on.
- iOS limits: a per-app memory limit (mmap'd weights are not counted) and a GPU working set (weights are counted).
  iOS closes the app without warning when either is passed, which is why fit is estimated before a download and
  checked again before a load.
- The 4-bit attention cache is used only for Bonsai 2.5 at 16K and above; it garbled other models, which always keep
  a full-precision cache.
- Bonsai 2.5 has recurrent-state layers, so its memory cannot be rewound to an arbitrary point. The engine only
  appends; regenerate, edit and trimming clear and re-read the conversation when a rewind is not possible.
- The system prompt (tools + instructions) is read once and its state saved in the Caches folder (about 190 MB per
  variant), so later chats do not wait for it.
- For scale: Bonsai 2.5 27B (6.0 GB of weights) writes about 11 tokens/s on an iPhone 18 Pro Max. Smaller models are
  faster roughly in proportion to their size.
- A `garth://ask?q=…` link opens a new chat with the question in the message box; it is not sent for you.
- Stop is per chat (`CancelToken`): it holds while a request waits in the engine queue, and a stopped or cut-off
  reply never runs a half-written tool call.

## Licence
Garth is released under the MIT License (see `LICENSE`). It builds against
[PrismML's fork of llama.cpp](https://github.com/PrismML-Eng/llama.cpp) (MIT). Models are downloaded from their
publishers under their own licences; the in-app Acknowledgements screen lists the ones Garth fetches itself.

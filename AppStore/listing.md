# App Store listing for Garth AI 1.0

Text to paste into App Store Connect. Screenshots come in three sizes, one folder per App Store Connect slot:
- `screenshots-medium/` 1206 × 2622: "iPhone with Dynamic Island (medium display)", the slot Apple requires
- `screenshots/` 1320 × 2868: "iPhone with Dynamic Island (large display)"
- `screenshots-6.5/` 1284 × 2778: "iPhone with Face ID (large display)"

The other two are resized from the large set;
retake them with `TEST_RUNNER_SHOTS_DIR=<folder> xcodebuild … test -only-testing:GarthUITests/StoreScreenshots`.

## App information
- **Name:** Garth AI (the name on the Home Screen stays "Garth")
- **Subtitle (30):** Private AI chat on your iPhone
- **Bundle ID:** org.davidlaporte.garth
- **Primary category:** Productivity. **Secondary:** Utilities
- **Price:** Free
- **Copyright:** 2026 David LaPorte
- **Privacy policy URL:** https://davidlaporte.org/garth/privacy/
- **Support URL:** https://davidlaporte.org/garth/support/

## Promotional text (170)
Chat with AI models that run entirely on your iPhone. No account, no subscription, and your conversations never leave your device.

## Description
Garth runs AI models directly on your iPhone instead of in the cloud. There's no account to create, nothing to subscribe to, and your conversations stay on your device.

PRIVATE BY DESIGN
• Replies are generated on your iPhone, so Garth works offline once a model is installed
• Chats, memories and settings are stored only on your device
• No account, no analytics, no ads

THE RIGHT MODEL FOR YOUR IPHONE
• Garth recommends models that fit your iPhone's memory and shows how well each will run
• Models tested in Garth are marked Verified
• Download open models from Hugging Face, including Ternary Bonsai 2.5 on the newest iPhones and lighter models for older ones
• On supported iPhones, Apple's built-in on-device model is ready instantly with no download
• Each model keeps its own temperature and context window. Garth recommends a window for your iPhone and shows how much memory each size would use
• A memory gauge in every chat shows how close your iPhone is to its limit

HELPS WITH YOUR DAY
With your permission, Garth can use tools as it answers:
• Check and add calendar events and reminders
• Look up contacts, find photos, set alarms and timers
• Do exact arithmetic, unit conversions and date calculations
• Search your past chats
• Search the web, read a page or check the weather (off by default)

You decide which tools Garth can use, and any of them can be turned off.

AND MORE
• Ask about photos and documents with models that can see images
• Talk using voice mode, or dictate
• Preview web pages and drawings the model creates
• Write your own instructions for how Garth answers
• Long chats are compacted automatically, so Garth keeps the thread
• Turn on thinking mode for harder questions
• Start a temporary chat that is never saved

GOOD TO KNOW
• Models range from under 1 GB to about 6 GB and download over Wi-Fi
• Larger models need a recent iPhone. Garth shows which models fit yours and won't download one that can't run
• On-device models can make mistakes, so double-check anything important

Created using Bonsai by Prism ML.

## Keywords (100)
AI,chat,offline,private,local,LLM,assistant,on-device,GGUF,model,voice,bonsai,gemma,qwen,llama

## Age rating answers
- Unrestricted web access: **Yes** (the optional web tools and Canvas can show web content)
- User-generated content / social features: No
- Everything else (violence, mature themes, gambling, contests, medical): None/No. This is a general-purpose AI chat app, so if Apple asks about AI chat, answer that the app can generate text on any topic.
- Expected result: 17+ (or the equivalent in the current rating scale).

## App Privacy ("nutrition label")
- **Data collection:** Data Not Collected. Garth has no account, no analytics and no server of its own.
- **Tracking:** No.

## Export compliance
Uses only the encryption built into iOS (HTTPS). `ITSAppUsesNonExemptEncryption` is already set to false in the build.

## Notes for App Review
Garth is a chat app that runs language models on the device. There is no account or login.

How to try it:
1. On a device with Apple Intelligence switched on, Garth is usable straight away: open the app and send a message. The model named at the top of the chat is Apple's on-device model.
2. On any device, tap the model name at the top → Models… → Discover. Garth lists open models from Hugging Face that fit the device. A small one such as "gemma 3 1b" (about 0.8 GB) downloads quickly over Wi-Fi. Tap it in Models to use it, then send a message.
3. The Tools button under the message box turns tools on or off. Asking "remind me to water the plants" shows a tool in use (it will ask for Reminders permission).

What the app downloads:
- Model files (GGUF format) that the user chooses, from huggingface.co. These are data, not executable code; they are run by the llama.cpp library that ships inside the app.
- One small model (about 370 MB) used only to write short titles for chats. It downloads once over Wi-Fi.
- Each download is checked against the checksum Hugging Face publishes.

Permissions, each requested only when a feature first needs it:
- Calendars, Reminders, Contacts, Photos, Location, Apple Music, AlarmKit: tools the model can use when the user asks for something that needs them. Each tool has its own switch in Settings.
- Camera and Photos: attaching a picture to a message.
- Microphone and Speech Recognition: dictation and voice mode.
Information read by these tools is given to the on-device model to answer the user. It is not sent to the developer or any server. The optional web tools send search terms to DuckDuckGo, fetch pages the user asks about, and ask Open-Meteo for weather.

Other notes:
- "Canvas" shows HTML or SVG that the model wrote, in a web view with no access to the app's data. It has no network access unless the user has turned the web tools on.
- A garth://ask?q=… link opens a new chat with the text in the message box; it is not sent automatically.
- The app requests the increased memory limit entitlement because large models need it.

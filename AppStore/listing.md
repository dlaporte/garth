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
A screen recording made on an iPhone 18 Pro Max is attached. It starts at launch and shows downloading a model, chatting, attaching a photo, a tool in use and Settings.

1. PURPOSE AND AUDIENCE
Garth is a private AI chat assistant. The language model runs on the iPhone itself, so conversations are never sent to a server. It is for adults who want an AI assistant without an account, a subscription or their conversations leaving the device, and for people who want to try open models on their own phone. It also works with no connection once a model is downloaded.

2. HOW TO USE IT
There is no account, login or purchase. Nothing needs to be set up beforehand.
- Open the app, tap the model name at the top, then Manage Models… → Discover. Garth lists open models that fit the device. "gemma-3-4b-it" (about 2.5 GB) downloads over Wi-Fi and can also see pictures. Tap it to make it the active model.
- Type a message and send it. The reply is written on the device.
- The + button attaches a photo or file. Ask a question about the photo.
- Tools need a model that supports them, such as "Qwen3 1.7B" (about 1.1 GB). With one active and the Tools chip under the message box on, "remind me to water the plants tomorrow" shows a tool in use (iOS asks for Reminders permission).
- On a device with Apple Intelligence switched on, Apple's on-device model is also listed and works without any download.
- Settings holds instructions for how Garth answers, the switch for each tool, memories, voice and "Delete all chats".

3. EXTERNAL SERVICES
Garth has no server of its own, no analytics and no advertising. The AI runs on the device with the open-source llama.cpp library that ships inside the app; no AI service is used.
- huggingface.co: lists and downloads the model files (GGUF) the user chooses. These are data, not executable code. Each is checked against the checksum Hugging Face publishes. One small model (about 370 MB) is downloaded to write chat titles.
- Apple frameworks on the device: Apple Intelligence (Foundation Models) where available, Speech, EventKit, Contacts, Photos, MusicKit, AlarmKit, Core Location.
- Optional web tools, only when the user has them on and the model uses them: DuckDuckGo (search terms), Open-Meteo (weather for a place name), and web pages the user asks about.
There are no authentication, payment or data providers.

4. REGIONS
The app works the same in every region. It is in English. Apple Intelligence as a model choice depends on Apple's own device and region availability; every other feature is identical everywhere.

5. REGULATED INDUSTRY
Not applicable. Garth is a general-purpose assistant and is not a medical, financial, legal or other regulated service.

6. USER CONTENT, ACCOUNTS, PAID CONTENT
None of these exist. There is no account, nothing is shared between users or published, and nothing is sold in the app.

PERMISSIONS, each requested only when a feature first needs it
- Calendars, Reminders, Contacts, Photos, Location, Apple Music, AlarmKit: tools the model can use when the user asks for something that needs them. Each has its own switch in Settings → Tools.
- Camera and Photos: attaching a picture. Microphone and Speech Recognition: dictation and voice mode.
What these tools read is given to the on-device model to answer the user and is not sent anywhere.

OTHER
- "Canvas" shows HTML or SVG the model wrote, in a web view with no access to the app's data.
- A garth://ask?q=… link opens a new chat with the text in the message box; it is not sent automatically.
- The increased memory limit entitlement is requested because large models need it.

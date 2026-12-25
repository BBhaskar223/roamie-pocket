# Roamie Pocket

A personal assistant for iPhone, inspired by [Roamies](https://github.com/KenKaiii/Roamies) (desktop, AGPL-3.0).
This is new Swift code written for iOS, not a port: none of the Roamies source is copied here.

**Status:** version 1.1. GitHub's Macs build it and run its tests. 1.0 ran on an iPhone 16 Plus; 1.1 fixes what went wrong there
(commands, listening, voice, false "done" answers, the island) and still needs checking on the phone.

**Not built:** ordering from Zepto (it doesn't publish how its tools work), noticing places, and screen recording. Blinkit and Amazon open
at a search and you finish there. `AGENT_PROMPT.md` has the full list of what is written and what is missing.

## What it does

- Ask by typing, talking or Siri: "Hey Siri, ask Roamie".
- Does clear commands straight away, before any AI: open an app, message or call someone, search a shop, set a reminder. You still press Send, Call and Add.
- Speaks with the best voice on your iPhone. Settings > Voice shows how to download a natural one. Apps can't use Siri's own voice.
- Morning briefing, evening look-ahead, heads-up before events, clash warnings.
- Reminders and promises with Done, Snooze and Tomorrow buttons, one-off or repeating.
- An inbox of WhatsApp and other app notifications (iOS 27 Shortcuts pass them on), sorted by urgency and whether you owe a reply.
- Reads any screenshot: Back Tap, get an answer about what's on screen.
- Summarises an exported WhatsApp chat (`_chat.txt`).
- Drafts WhatsApp messages, texts, calls and events. You approve every one.
- Turns a link, photo, PDF or chat into a summary, PDF or note, saved where the Files app can see it.
- Fills a Swiggy Instamart basket. It orders only when you tap Place order, with cash on delivery, inside limits you set.
- Sends your own "I'm busy" message after a missed call, only to people you list, through a Shortcuts automation.
- Changes some iPhone settings through a shortcut you make, and sorts one folder you pick, with Undo.
- Shows what it is doing: a bubble under the island while Roamie is open, and in the Dynamic Island itself once you leave (iOS never shows an app there while it is open). Widgets for the Home Screen, Lock Screen and Control Center.
- Remembers facts and learns how you like things done. You can see, correct or forget all of it in Mind.
- Notices apps, notifications and your day only if you switch that on. Kept on the iPhone for 7 days.
- Face ID lock. One-time codes and card numbers are never saved.

## Choosing the AI

Pick who answers in Settings, or from the menu at the top of the chat. For one question: "Hey Siri, ask Roamie with Gemini".

| AI | How you connect it | Who pays |
| --- | --- | --- |
| Apple's AI (default) | Nothing to do: turn on Apple Intelligence | Free, offline, private |
| ChatGPT | **Continue with ChatGPT**, your normal account | Your ChatGPT plan, within its limits |
| Claude | API key from [platform.claude.com](https://platform.claude.com/keys/api-keys) | Your Console balance. [Max, Ultra and Team plans include monthly API credits](https://platform.claude.com/docs/en/about-claude/api-credits-for-subscribers); Free and Pro don't |
| Gemini | API key from [Google AI Studio](https://aistudio.google.com/apikey) | Free tier, or paid. On the free tier Google may use what you send to improve its products |
| OpenAI | API key from [platform.openai.com](https://platform.openai.com/api-keys) | Your OpenAI balance |

**Auto** uses Apple's AI first and an online one for research and long writing. If an online AI fails, Apple's AI answers and
says why. Roamie never switches to another online AI you didn't choose. Each online AI needs its own permission to read messages and contacts.

Siri itself isn't one of the AIs: it passes your question to Roamie and reads the answer out. Apps can't use Siri's own model.

Anthropic doesn't allow other apps to use a Claude subscription sign-in, and Google's developer docs only offer keys, so those two need a key. ChatGPT plan use follows
[OpenAI's guide](https://developers.openai.com/siwc/token-sharing-open-source) for **open-source and locally hosted apps**. That guide
is a preview and doesn't cover iPhone apps specifically. If you sell this app or run it for other people, you need OpenAI's approval first.

## Install from Windows

1. Create an empty GitHub repository and upload everything in this folder, including the hidden `.github` folder.
   Mac build minutes are free for public repositories; private ones use your monthly allowance faster.
2. Open the repository's **Actions** tab and wait for **Build iPhone app**. If it fails, the log goes to your coding agent.
3. Open the finished run and download **RoamiePocket-ipa**. Unzip it to get two files. Use `RoamiePocket.ipa`.
   If Sideloadly refuses it, use `RoamiePocket-plain.ipa`: the same app, but its widgets only offer Ask and Talk.
4. Install [Sideloadly](https://sideloadly.io) and iTunes from Apple's site, plug in the iPhone, drag in the `.ipa`, and
   sign in with your Apple ID.
5. On the iPhone: Settings > Privacy & Security > Developer Mode on, then Settings > General > VPN & Device Management > trust your Apple ID.
6. Turn on Apple Intelligence in Settings. Open Roamie, then Settings > Connect my apps.

With a free Apple ID the app stops opening after 7 days until you sideload it again. Your data stays as long as you don't delete the app. A paid Apple Developer account lasts a year.

On a Mac instead: follow [MAC_STEPS.md](MAC_STEPS.md).

## Layout

| File | Job |
| --- | --- |
| `Sources/Logic.swift` | Pure rules: times, repeats, triage, code filter, chat parsing, routing. Tested. |
| `Sources/Commands.swift`, `Doer.swift` | Clear commands understood by rules (tested), and carrying them out |
| `Sources/Store.swift` | The one saved file, and the Keychain |
| `Sources/PhoneData.swift` | Calendar, reminders, contacts, steps, status |
| `Sources/Planner.swift` | Notifications and briefings |
| `Sources/Toolkit.swift` | Tools the AI can call |
| `Sources/Brain.swift` | Picks who answers; on-device model and plain rules |
| `Sources/Cloud.swift` | Claude, ChatGPT, OpenAI and Gemini |
| `Sources/OpenAISignIn.swift` | Continue with ChatGPT |
| `Sources/Senses.swift` | Speech and screenshot text |
| `Sources/Intents.swift` | Siri and Shortcuts |
| `Sources/Everyday.swift`, `Pages.swift` | Pure rules for busy replies, orders, settings, memory, web pages. Tested. |
| `Sources/Shops.swift` | Swiggy and Zepto. Only `Shopper.placeOrder` can buy |
| `Sources/Documents.swift` | Reading pages and files, summaries, PDFs, folder sorting |
| `Sources/Island.swift` | Dynamic Island, and the job Stop can stop |
| `Sources/RoamieApp.swift` | App start, moving between screens, the character |
| `Sources/*View.swift`, `*Views.swift`, `Pieces.swift`, `Accounts.swift` | Screens |
| `Shared/`, `Widgets/` | Colours, character and buttons for both; widgets and island |

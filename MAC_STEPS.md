# Put Roamie on your iPhone with a Mac

The app has never been compiled, so expect step 5 to show errors the first time. That is normal: step 6 is where your coding agent fixes them.

## What you need

- A Mac with an Apple chip (M1 or later) on macOS 26.6 or later. The current Xcode doesn't run on Intel Macs.
- Plenty of free disk space: Xcode and its iPhone files are large.
- Your iPhone 16 Plus, its cable, and your Apple Account. A free account works.
- A coding agent, such as Claude Code or Codex.

## 1. Copy the project

Copy the whole `RoamiePocket` folder to the Mac, for example to Documents. Use a USB stick, Google Drive or iCloud.

## 2. Install Xcode

Get **Xcode** from the App Store. Open it once, accept the terms, and let it install iOS support. Then go to Xcode > Settings > Accounts and add your Apple Account.

## 3. Install the project tool

Install Homebrew from https://brew.sh, following the instructions on that page. Then open **Terminal** and run:

```
brew install xcodegen
```

## 4. Make the project yours

1. Open `project.yml` in TextEdit. Change `com.example.roamiepocket` to something only you would use, such as `com.yourname.roamiepocket`. It appears three times: keep `.widgets` and `.tests` on the ends. Change it after `group.` in `Support/App.entitlements` and `Shared/Glance.swift` too.
2. In Terminal, type `cd ` with a space, drag the `RoamiePocket` folder into the window, and press Return. Then run:

```
xcodegen generate
```

3. Double-click the new `RoamiePocket.xcodeproj`.
4. Click the blue project icon, pick the **RoamiePocket** target, open **Signing & Capabilities**, tick "Automatically manage signing", and choose your name under Team. Do the same for **RoamieWidgets**.

Running `xcodegen generate` again clears that Team choice. Ask your agent to save your team ID in `project.yml` so it stays.

## 5. Put it on the iPhone

1. Connect the iPhone and tap **Trust**.
2. In Xcode, choose your iPhone at the top of the window and press the Run button.
3. If it asks for Developer Mode: on the iPhone, Settings > Privacy & Security > Developer Mode, turn it on and restart.
4. If the app won't open: Settings > General > VPN & Device Management, tap your account, then Trust.
5. Turn on Apple Intelligence in Settings, so the free AI works.

With a free account the app stops opening after 7 days. Connect the iPhone and press Run again: your data stays, as long as you don't delete the app. A paid Apple developer account lasts a year.

## 6. Let your agent finish it

1. Open your coding agent in the `RoamiePocket` folder.
2. Open `AGENT_PROMPT.md`, copy everything below the line, and paste it in.
3. It should first fix the build, then run the tests, then finish the missing parts one at a time. The pictures to match are in `Design`.
4. Try each part on your iPhone before it starts the next. Three things need testing early: signing in to Zepto, signing in to Swiggy, and whether a busy reply can go out on WhatsApp without a tap.

## 7. Let the Mac use your other iPhone apps (optional)

This is the closest thing to Skydive for your phone. It works without Roamie.

1. Use the same Apple Account on both devices, with two-factor authentication. Turn on Wi-Fi and Bluetooth on both. The iPhone needs a passcode.
2. Lock the iPhone and keep it near the Mac. Open **iPhone Mirroring** on the Mac and approve it on the iPhone. It isn't available in the EU.
3. Install the ChatGPT app for Mac and open **Skydive** from the bottom left. It needs a ChatGPT Pro or Business Premium plan, and permission to see and control the screen.
4. Ask for something small first, such as "In the iPhone Mirroring window, open Clock and set a 5-minute timer".

Stay and watch. End each request with "stop before you pay, order, send or delete anything" and do that last step yourself. Close banking and password apps first. To stop it, press Escape twice. Don't use it to shop on Amazon, which bars AI agents.

## You can already try this today

- **Zepto in Claude Code:** `claude mcp add --transport http --scope user zepto https://mcp.zepto.co.in/mcp`. Then sign in with `/mcp`.
- **Swiggy in ChatGPT:** Swiggy Food and Instamart are in ChatGPT's plugin directory.

These place real orders. Check the basket and total before you say yes.

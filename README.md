# Clearleaf

A calm Markdown reader and editor for Mac, iPad and iPhone.

Markdown is plain text with small marks in it, like `**bold**` and `# Heading`. Clearleaf shows it as a clean page, and lets you edit it when you want to.

![Clearleaf on a Mac, with Markdown on the left and the finished page on the right](docs/mac.png)

## What it does

- Opens `.md` and `.markdown` files as a formatted page: headings, tables, task lists, quotes and code.
- Lets you edit. The Mac has Preview, Edit, and Split, which shows both side by side. The iPad and iPhone switch between Edit and Preview.
- Changes your file only when you press Save. Until then, your edits are kept as a draft on your device, and the draft comes back after a crash.
- Stops before saving over a file that another app has changed. You can save a copy and keep both.
- Has five themes (System, Paper, Midnight, Woodland, Plum) and adjustable text size.
- Works offline. It has no account, no tracking and no server. Web links open in your browser when you click them.

## What it does not do

- **Pictures show as text.** You see `[Image: description]` where the picture would be.
- **Raw HTML shows as text.** It is never run.
- Links to local files do nothing. Only `http` and `https` links work.
- It opens one document at a time.
- Files must be UTF-8 text, 5 MB or smaller.

There is no ready-made download. You build it yourself, and it takes a few minutes.

## Build it on a Mac

You need an Apple Silicon Mac and Apple's Command Line Tools. If you don't have the tools, run `xcode-select --install`.

```sh
git clone https://github.com/Ineffable2929/clearleaf-markdown.git
cd clearleaf-markdown
zsh build.sh
open Clearleaf.app
```

Try it with `samples/Garden plan.md`. To keep the app, drag `Clearleaf.app` to your Applications folder.

To open every Markdown file in Clearleaf, select one in Finder and choose **File > Get Info**. Under **Open with**, pick Clearleaf and click **Change All**.

The app is signed only for local use. A copy you build runs on your own Mac. If you send it to someone else, macOS will warn them and block it, so send them this page instead.

### Mac shortcuts

| Keys | Action |
| --- | --- |
| ⌘O, ⌘N, ⌘S | Open, New, Save |
| ⇧⌘S | Save As |
| ⌥⇧⌘S | Save Copy |
| ⌘1, ⌘2, ⌘3 | Preview, Edit, Split |
| ⌘+, ⌘−, ⌘0 | Bigger, smaller, normal text |

You can also drop a file onto the bar at the top of the window.

## Put it on an iPad or iPhone

<img src="docs/ipad.png" alt="Clearleaf on an iPad, showing a garden plan with a table and a task list" width="420">

You need [Xcode](https://developer.apple.com/xcode/), an Apple ID, and iPadOS or iOS 17 or later.

1. In Xcode, open **Settings > Accounts** and add your Apple ID.
2. Open `iPad/Clearleaf.xcodeproj` or `iPhone/Clearleaf.xcodeproj`.
3. Click **Clearleaf** in the sidebar, choose the **Clearleaf** target, and open **Signing & Capabilities**.
4. Pick your name under **Team**.
5. Change **Bundle Identifier** from `com.example.clearleaf.ipad` or `com.example.clearleaf.iphone` to something of your own, such as `com.yourname.clearleaf`.
6. Connect your device, choose it at the top of the window, and press **Run**.
7. If the device asks, turn on **Developer Mode** in **Settings > Privacy & Security**. You may also need to trust your Apple ID in **Settings > General > VPN & Device Management**.

With a free Apple ID, the app stops opening after 7 days. Press **Run** again to renew it. A paid Apple developer account lasts longer.

## Known limits

- **Editing and saving have not been checked on a real iPad or iPhone.** They pass automated tests in Apple's simulators. Keep a backup of anything important until you have tried it on your own device.
- Files that live in iCloud Drive or another cloud service have not been tested when two devices change the same file.
- The Mac app has been tested on macOS 27 only. The copy you build runs on your version of macOS or newer.
- On the Mac, a file that another app changes is not reloaded on its own. Open it again to see the new version.
- Typing may slow down in files close to 5 MB, because the draft is saved after every change.
- The Mac app uses the standard blank app icon. The leaf icon is on iPad and iPhone.

## Tests

```sh
python3 tests/quick-checks.py                 # fast; needs Node
zsh editing-tests/run-mac.sh                  # opens a separate test copy of the Mac app
zsh iPad/build.sh && python3 editing-tests/run-simulators.py iPad
zsh iPhone/build.sh && python3 editing-tests/run-simulators.py iPhone
```

The tests use made-up files and their own app identifiers, so they leave your app and documents alone. The last two need Xcode with an iOS simulator installed. If Xcode is installed but not selected, put `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` in front of each command.

## Where things are

| Folder | What is in it |
| --- | --- |
| `Sources` | The Mac app |
| `iPad`, `iPhone` | The two mobile apps and their Xcode projects |
| `iPad/Sources/Editing.swift` | Drafts and saving, used by all three apps. The iPhone has an identical copy. |
| `SharedAssets` | The leaf icon and how to redraw it |
| `vendor/marked` | The library that turns Markdown into a page |
| `tests`, `editing-tests` | Tests |

## License

MIT. See [LICENSE](LICENSE). Clearleaf includes [marked](https://github.com/markedjs/marked), which has its own license in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

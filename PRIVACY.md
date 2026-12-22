# Privacy

Nothing you type leaves your Mac. Naimer Keyboard has no account, sends no usage statistics and has no server of its own. This page lists everything this version reads, keeps and downloads, and how to check that yourself.

## In short

- **Read while it is on, kept in memory only:** the keys you type, the text around the cursor, and up to about 1,500 characters of text shown above it in the same window; in a terminal app ([What it reads](#what-it-reads) names them), only the keys. `naimer-keyboard screen-text off` stops it reading the text above.
- **Read only if you allow it, kept in memory only:** the names in your contacts. macOS asks you once; if you click Don't Allow, they are not read.
- **Kept on your Mac, as plain text that any program you run can read:** the lines you finish with Return, which it learns your writing from, and how often you slip on each key. Never a line with six or more digits, nor one from a private window of Firefox or Chrome, and a one-word line only from a search or an address bar, a chat or an e-mail. `naimer-keyboard learning off` stops it, `naimer-keyboard learning delete` deletes them.
- **Never read or learned:** password fields, the lock screen, macOS's password windows, the password managers, authenticators and wallets named in [What it reads](#what-it-reads), and the passwords a terminal on this Mac asks for (sudo, ssh, git, passwd): there your keys pass through untouched.
- **Switch the keyboard off** for a password that another machine asks for through ssh (its sudo, for example), before typing a password or a wallet's recovery words anywhere they are not hidden, and in private windows of any browser other than Firefox and Google Chrome (such as Safari, Edge, Brave, Arc, Vivaldi, Opera, Chromium, Chrome's Beta, Dev and Canary, or Firefox's forks), whose lines are learned.
- **Network:** only GitHub (`github.com` and its download server `release-assets.githubusercontent.com`: the update check, the release files and uv) and, at install and when an update needs them, Python from Astral's `releases.astral.sh` (from GitHub when that does not answer) and the Python packages from `pypi.org` and `files.pythonhosted.org`.

## What it reads

While the keyboard is **on**, the app reads these through macOS's Accessibility permission and hands them to the decoder, a Python process the app starts on the same Mac. They are kept in memory only and never written to disk, except what is described under [What it keeps](#what-it-keeps).

- **The keys you type**, with the time of each.
- **The keyboard layout selected in macOS**: the character each key types, with and without Shift, to know which letters your keys stand for.
- **The text in the field you type in**, so that a new line continues what is already there: before the cursor, and after it when little stands before it (in Firefox's one-line fields, its address bar and search box among them, always). So that what you type next continues what now stands before the cursor, it is read:
  - when you come to the field, unless you typed in it lately;
  - until you type in it, again whenever the text above it is read again: a moment after you come to it, now and then while you do not type, after a scroll or a click, and when the keyboard starts again;
  - at any time, just after a key or click that can change the text or move the cursor other than by typing: an arrow key, Home, End, Page Up or Down, Escape, a selection, a delete while no word is being typed, paste, undo, any other shortcut, Tab, a function key, a letter typed with Option or in another input source, or a click; after another app comes to the front, your Mac wakes or keys were missed; and when the word typed right after one of these ends;
  - in Firefox, Chrome or Safari, again shortly after each key you type in a web page's text boxes and in the address bar (in Firefox, its search box too, both also after a click and after the moments of the item above), to see what the box holds now; in a Mac app's own text fields, again after each space and when you press both Shift keys, to follow the app's own changes (a dash, a correction); in Spotlight, after a correction by the keyboard that deleted text there.
- **The text shown above the field** in the same window, up to about 1,500 characters: earlier messages in a chat (with who sent each, and the chat's name and topic, where the app shows them), the document you are writing, and, when the field is not in a web page, the window's title. `naimer-keyboard screen-text off` stops this and the first three readings of the field's own text listed above; those of the fourth item go on.
- **In a terminal app** (Terminal, iTerm2, Ghostty, kitty, WezTerm, Alacritty, Warp, Hyper, Tabby), nothing on the screen: only the keys, and whether a program in it is asking for a password (below). A terminal inside another app, such as an editor's, is read like the rest of that app.
- **In Thunderbird** (and Thunderbird Beta, Thunderbird Daily and Betterbird), where you are, since the keyboard works only in a compose window and in text boxes such as the search at the top, the quick filter and a dialog's text field. At each key you press in Thunderbird, before each change the keyboard makes to your text there and before it reads the text above, the app asks Thunderbird which window has the focus and asks up to four of that window's direct children for their document identifier (`msgcomposeWindow` in a compose window); it asks nothing below them for this. Outside a compose window it also asks which element has the focus, and asks that element for its role, the names of its attributes and, when it has a text selection, whether its value can be changed and its subrole; never its value, title or text for this. There the text shown above a text box, such as your mail list, is not read; the box's own text is read as in any other field. It also asks Thunderbird for its role, which turns on Thunderbird's accessibility support. Only the answers are kept, in memory: whether the window is a compose window, another of its windows, a system panel, or did not answer; text box or not; whether it is a search box; and which element it was, to see whether the focus has moved. The log holds counts, among them the role of an element your keys were not taken in.
- **In Finder**, the names of the files shown beside the search field you type in.
- **The app you are typing in** (its bundle id), to tell a search field, an address bar, mail, a chat or a terminal apart.
- **The names of your applications** in `/Applications`, `/System/Applications` and `~/Applications`, read when the decoder starts, and by the decoder check before an update goes in, also while the keyboard is off, for what you type in Spotlight.
- **Spotlight's keyboard shortcut**, from macOS's own settings, to know when Spotlight opens.
- **The windows on screen**: which app each belongs to and where it is, never what is in it, to see Spotlight's panel and the windows where macOS asks for a password.
- **Your clicks and scrolls**: that they happened and, when a click ends, where the pointer is, to notice that the cursor or the page moved. The positions are never kept.

**The names in your contacts** are read only if you allow it, through macOS's Contacts permission:

- **What:** each contact's first name, last name and nickname, and nothing else of a contact: no number, address, e-mail address, note or picture.
- **When macOS asks:** once, while the keyboard is on and you are not typing: soon after an install, or after the update that brought this. If you click Don't Allow, nothing of your contacts is read, the keyboard works as it did without them, and it does not ask again.
- **When they are read:** after you click Allow, then each time the app starts, and again when a contact changes.
- **Where they stay:** in the memory of the app and the decoder on this Mac. The list is not written to a file, a setting or the log, and it is not sent anywhere. The log holds how many names there are. A line you type that has a name in it is kept like any other line, as [What it keeps](#what-it-keeps) says.
- **To stop it:** run `defaults write com.jacknaimer.naimer-keyboard contacts -bool false`, then switch the keyboard off and on; the names then leave its memory. Or turn off Naimer Keyboard in System Settings > Privacy & Security > Contacts.
- **In the code:** `app/Sources/App/ContactBook.swift` (the only file that opens the contacts), `app/Sources/Core/ContactNames.swift` and `decoder/homerow/sentence/contacts.py`.

While the keyboard is **off**, the app reads nothing but whether a key was pressed, to tell two or three taps of the right Option key from ordinary typing.

**Never read, never learned:** password fields (macOS's secure text input), the lock screen, the windows where macOS asks for a password or a sign-in, and the password managers, authenticators and crypto wallets on the list `hardNever`: the password managers 1Password, Keychain Access, Passwords, Bitwarden, Proton Pass, Keeper, NordPass, RoboForm, Enpass, Strongbox, KeePassXC, KeePassium, MacPass, LastPass, Dashlane, Secrets, Buttercup, SafeInCloud, Passbolt, Zoho Vault, Passwarden and pwSafe; the authenticators Ente Auth, Yubico Authenticator and Zoho OneAuth; the wallets Ledger Live (now Ledger Wallet), Trezor Suite, Electrum, Sparrow, Wasabi, Bitcoin Core and Atomic Wallet. There the keyboard does nothing at all: your keys pass through untouched. A password manager, authenticator or wallet not named here, and a password manager's extension inside a browser, are read like any other app, except their password fields: switch the keyboard off there. So is a password you type into another computer through a remote desktop or screen sharing app, which the keyboard cannot see. In the code: `app/Sources/Core/AuthGuard.swift`, the list `hardNever` in `app/Sources/Core/AboveText.swift`, and `authReason()` and `key(_:)` in `app/Sources/App/Engine.swift`.

**Passwords in a terminal:** when a program in a terminal asks for a password (sudo, ssh's own question, git, passwd), the terminal stops showing what you type; the keyboard sees that, in a terminal app or in an editor's own terminal, and lets the keys pass through untouched. To see it, at a line's first key it reads the modes of your terminals (whether they show what is typed), when each was last read, and the list of running programs, never a terminal's text. Not recognised: a password that a program on another machine asks for through ssh, programs that read it key by key (some databases, npm), and one asked for in Emacs's minibuffer. Switch the keyboard off for those. A line typed into a terminal program that reads key by key is decoded and learned like any other line. In any case no line with six or more digits in all is kept (a card number, a code, a phone number), and a one-word line only from a search, a chat or an e-mail. In the code: `PasswordTTY` in `app/Sources/Core/AuthGuard.swift`, `terminalPassword(_:)` in `app/Sources/App/Engine.swift`, and `worth_keeping` in `decoder/homerow/record.py`.

**Private browser windows:** in Firefox (with its Developer Edition and Nightly) and Google Chrome, a line typed in a private window (Private Browsing, Incognito, Chrome's guest window) is never learned: it is decoded, and nothing of it is kept but what its words add to the slip counts (numbers, no text). To tell, the app reads the focused window's title, once per window, and in Firefox the names of the pages around the field; they answer that question alone and are never kept, logged or sent. A line whose window could not be told by its end is not kept either. In any other browser (Safari, Edge, Brave, Arc, Vivaldi, Opera, Chromium, Chrome's Beta, Dev and Canary, Firefox's forks) a private window cannot be told, and what you finish there is learned like any other line: switch the keyboard off there if you don't want that.

## What it keeps

Everything is in `~/Library/Application Support/Naimer Keyboard/` and `~/Library/Logs/Naimer Keyboard/` and, for the app's settings, in macOS's preferences (`~/Library/Preferences/com.jacknaimer.naimer-keyboard.plist`: the layout, the hand, whether all 26 letters are on their own keys, whether the text above is read, whether the names in your contacts are used and whether you last switched the keyboard on or off, once you change them; whether macOS's question about your contacts has been shown; and anything macOS itself notes for an app; unless you turn off the setting `autoHand`, four counts of your runs of keys on one half of the keyboard (numbers only), in `com.jacknaimer.naimer-keyboard.counts.plist` beside it). Only your macOS account (and an administrator of the Mac) can open the first folder, but nothing in it is encrypted: any program you run can read it. Such a program can also change the keyboard's files there, the decoder's among them, and so see what you type while the keyboard is on; it cannot take the keyboard's Accessibility permission for itself: only the signed app holds it, and the decoder runs as a program of its own, without it.

| What | Where | Why |
|---|---|---|
| Each line you finish with Return: its text, the time and the kind of place (search or address bar, mail, chat, terminal or AI assistant). Never a line with six or more digits in all, and a one-word line only from a search or an address bar, a chat or an e-mail | `typed.jsonl`; when it passes 8 MB its oldest lines are dropped | so that the keyboard adapts to your writing: these lines are read back when the decoder starts |
| The same lines arranged for the decoder | `typed-earlier.txt`, `typed-recent.txt`, `typed-<kind>.txt` | made again from `typed.jsonl` each time the decoder starts |
| How often you make each kind of slip with each key, which key a slip hits instead, and how often you miss a space or type one too many: a few hundred counts, with how many words and slips they come from and the numbers that say which version they belong to (no text you typed, no words, no keys in their order, no times) | `slips.json` | so that the typing model learns which slips you make; read when the decoder starts |
| Your settings | `layout`, `learning-off`, `updates-off`, and macOS's preferences for `com.jacknaimer.naimer-keyboard` | |
| The installed release | `installed-release`, `last-update-check`, `rt/` (the decoder), `models/`, `venvs/` and the link `venv`, `uv-python/`, `uv-cache/`, `bin/uv`; while a new release waits, `staged-release` and `app-staged/`; `app-previous/` (the app before the last update), `bad-release` (a release whose app did not start or whose check failed) and `check-failures` (a release whose check could not run, tried again later), to go back to the release before | |
| Logs | `~/Library/Logs/Naimer Keyboard/`: `app.log` (and `app.log.1` before it) holds fixed event names, counts and timings (no text, no app names); `app-errors.log` error output from macOS and Swift, after a crash for example, if any; `update.log` the updater's messages: dates, release names and, in an error, paths of the keyboard's own files, which contain your account's name | to find problems |

A backup of your home folder (Time Machine, for example) holds these files like everything else in it, and keeps them after `naimer-keyboard learning delete` or `naimer-keyboard uninstall`.

`naimer-keyboard learning off` stops it keeping lines and slip rates and using what was kept; lines of the current session still help it, in memory only. `naimer-keyboard learning show` shows how many lines are kept, the newest ones, and whether slip rates are kept; `naimer-keyboard learning delete` deletes them all. `naimer-keyboard uninstall` removes everything listed here. Your answer about your contacts is kept by macOS ([Uninstall](docs/INSTALL.md#uninstall) says how to remove it).

## What it downloads

The app itself makes no network requests. The decoder has no network code: it imports no networking module and starts no other program (every release build checks this). Only the installer and the updater go online: with `curl`, and through uv, which downloads Python and the packages itself:

| When | Request | Why |
|---|---|---|
| At install, then about once a day (at most every 20 hours), unless `naimer-keyboard updates off`; at once when you run `naimer-keyboard update` | `https://github.com/jackn11/naimer-keyboard/releases/latest`, and `https://github.com` before it, from the update job | which release is the newest; whether the network is up |
| When there is a new release | the release's files on `github.com` and GitHub's download server `release-assets.githubusercontent.com` | the new decoder, app and checksums |
| At install, and when a release needs a new model | the model's release files on `github.com` and `release-assets.githubusercontent.com` | the language model, 1.3 GB |
| At install, and when a release needs a new Python environment and pins another uv | `https://github.com/astral-sh/uv/releases/download/...`, then `release-assets.githubusercontent.com` | uv, a Python installer, checked against a pinned checksum |
| At install | Python 3.12, uv's builds of python-build-standalone: from Astral's server `releases.astral.sh`, or, when it does not answer, from `github.com` and `release-assets.githubusercontent.com` | the decoder's Python, checked by uv |
| At install, and when a release changes its packages | `pypi.org` and `files.pythonhosted.org` | MLX, NumPy and tokenizers, each pinned by its hash in `requirements.txt` |

No request carries anything you type or anything personal. uv, like pip, tells the Python Package Index its own version, the Python version, the macOS version and the kind of processor; every download shows the server your IP address.


Every release's `SHA256SUMS` is signed with the keyboard's release key (`ssh-keygen -Y sign`), and the installer and updater check it with the public key in `scripts/release-key.pub` of the copy you have before they install anything, then check each file against `SHA256SUMS`. A release that someone else put on GitHub would not be installed.

**Updates install by themselves**, without asking, unless you run `naimer-keyboard updates off`: they are on by default. A release that changes what the keyboard reads, keeps or sends says so in the first line of its release notes; to read them before a release is installed, switch updates off and run `naimer-keyboard update` when you choose. Before a new release is put in place, its decoder is started once on an invented line, with an empty folder of its own: of yours it reads only the names of your applications, as above, and it keeps nothing. A release whose decoder does not work on your Mac is not put in place (this check runs only when about 2.2 GB of memory is free, which an 8 GB Mac with the model loaded may not have; then the release goes in unchecked).

## How to check it yourself

- The release files are built from this repository: `app/` (the app, `app/build.sh` builds it) and `decoder/` (the Python decoder). The data files beside the decoder are listed with their checksums in [docs/DATA.md](docs/DATA.md).
- See what is kept: `naimer-keyboard learning show`, or open `~/Library/Application Support/Naimer Keyboard/`.
- See what is read of your contacts: `app/Sources/App/ContactBook.swift` asks for three fields, `CNContactGivenNameKey`, `CNContactFamilyNameKey` and `CNContactNicknameKey`, and `grep -rn "import Contacts" app` shows that no other file opens them.
- Watch the network: `sudo lsof -i -n -P | grep -i -E 'naimer|python'` while you type shows no connection; Little Snitch or LuLu show the same.
- Search the code: `grep -rn -E 'URLSession|NWConnection|CFStream|socket\(|urllib|http\.client|import requests|subprocess|os\.system' app decoder` finds nothing.

## How to delete it

```
naimer-keyboard learning delete     # what it learned from your typing
naimer-keyboard uninstall           # everything: the app, the model, what it kept, the logs and the settings
```

# Install

## What it needs

- A Mac with Apple silicon (M1 or later) and macOS 14 or later; 16 GB of memory recommended.
- About 3 GB of free disk space while installing (the model takes 1.3 GB).
- The U.S. or ABC keyboard layout (QWERTY) selected in macOS. U.S. International - PC, with its dead keys, is untested.
- It is for English text: its model, word lists and typing-slip rates are English.
- The Accessibility permission, to read your keys and the text where you type, and to type the words in their place.
- The Contacts permission only if you want it to spell the names in your contacts.

## The question about your contacts

macOS asks whether Naimer Keyboard may access your contacts. The question comes by itself once the keyboard is on and its model has loaded, never in the middle of a line you are typing:

- **After an install** (with Install Naimer Keyboard or in Terminal): soon after you turned on Naimer Keyboard in the Accessibility list; if you typed your Mac password there, once you go to another app.
- **After an update** from version 1.0.20 or earlier, which installs by itself: a few seconds after you are back at your Mac and the pointer rests; if you have begun typing by then, a few seconds after you switch to another app, or after five minutes without a key in the same one, and not where a line is unfinished (Return ends a line).

What each answer does:

- **Allow:** the keyboard reads the first names, last names and nicknames in your contacts, and nothing else of them, so that it can spell them when you type them. They stay in its memory on this Mac ([details](../PRIVACY.md#what-it-reads)).
- **Don't Allow:** the keyboard works as it did without them, and does not ask again.

You can change your answer in System Settings > Privacy & Security > Contacts. If the question goes away before you answer it (a restart, for example), it comes again the next time the app starts. If macOS has forgotten your answer (after `tccutil reset`, or on a new Mac), run `defaults delete com.jacknaimer.naimer-keyboard contactsAnswered` and it comes again the next time the app starts.

## What the installer puts on your Mac

- The app in `~/Applications`, the model and the decoder in `~/Library/Application Support/Naimer Keyboard`, and the `naimer-keyboard` command in `~/.local/bin`.
- Two items in `~/Library/LaunchAgents`, which macOS announces as background items (System Settings > General > Login Items): the app, started at login, and the hourly update check, which macOS may list as bash, the program that runs it.
- If your `~/Applications`, `~/.local` or `~/.local/bin` lets its group or everyone write to it, the installer takes that away (from folders that are yours, not links), so that other accounts on this Mac cannot replace the app or the `naimer-keyboard` command.

Run `./install.sh` again, or open Install Naimer Keyboard again, to check and repair an install.

## Uninstall

```
naimer-keyboard uninstall
```

This removes the app, the model, what it learned, the logs and the settings. If the install stopped before it finished, `./scripts/uninstall.sh` in the folder you cloned does the same.

If you installed with Install Naimer Keyboard and `~/.local/bin` is not on your PATH, run it in Terminal as `~/.local/bin/naimer-keyboard uninstall`.

macOS keeps your answer about your contacts. To remove that too, run `tccutil reset AddressBook com.jacknaimer.naimer-keyboard` before you uninstall.

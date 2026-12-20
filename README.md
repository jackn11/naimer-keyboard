# Naimer Keyboard

Type with ten keys. Your fingers stay on the home row, each key stands for its whole column, and a language model running on your Mac works out which words you meant.

<img src="docs/demo.gif" width="500" alt="Typing a sentence with ten keys">

```
ghd ajkdk gflsh fls jjj;s lfdf ghd laah dlg
↓
the quick brown fox jumps over the lazy dog
```

It is for English text, on a Mac with Apple silicon and macOS 14 or later.

**[Download the installer](https://github.com/jackn11/naimer-keyboard/releases/download/installer/Naimer-Keyboard-Installer.dmg)**, then follow [Install](#install).

## How to type

- **Double-tap the right Option key** to switch the keyboard on or off. An **N** shows in the menu bar while it is on; when it is off, your keyboard works as normal.
- Type each letter with the home-row key under its column.

  | Key | a | s | d | f | g | h | j | k | l | ; |
  |---|---|---|---|---|---|---|---|---|---|---|
  | Letters | q a z | w s x | e d c | r f v | t g b | y h n | u j m | i k , | o l . | p ; / ' |

- Earlier words of the line can still change as you type on, up to 50 words back, and when you pause, the whole line shows as the keyboard reads it.
- If a word is wrong, press **both Shift keys** and let go at once: left one first for the next reading of the last word, right one first for the next reading of the whole line.
- To type a letter exactly, press its own key (`e` for e).
- Space, Return, Backspace, Caps Lock, digits and the other signs work as normal (Backspace with one exception, in [Typing](docs/TYPING.md)).
- **26 keys:** tap the right Option key three times quickly to type with every letter on its own key, as on any keyboard. The keyboard then only corrects your typos. Three more taps bring the ten keys back.
- `naimer-keyboard hand right | left | both`: type with one hand. Each key of that half also stands for its mirror key (j or f, u or r), and the keyboard picks which. With the ten keys, three quick taps of one Shift key do the same for that hand until you press a key of the other half, and the keyboard also switches by itself when you type with one hand (`defaults write com.jacknaimer.naimer-keyboard autoHand -bool false` turns that off, from the next time you switch the keyboard on).

## Privacy

Nothing you type leaves your Mac ([details](PRIVACY.md)).

## Install

You need a Mac with Apple silicon (M1 or later), macOS 14 or later, the U.S. or ABC keyboard layout and about 3 GB of free disk space ([details](docs/INSTALL.md#what-it-needs)).

### Easy install

1. [Download the installer](https://github.com/jackn11/naimer-keyboard/releases/download/installer/Naimer-Keyboard-Installer.dmg). If Safari asks whether to allow downloads from release-assets.githubusercontent.com, click **Allow**. Open the downloaded file, then open **Install Naimer Keyboard** in it.
2. The first time, macOS refuses to open it, because it is not notarized by Apple: go to System Settings > Privacy & Security, scroll to the bottom, click **Open Anyway** next to Install Naimer Keyboard, then **Open Anyway** again and enter your Mac password. The installer then starts by itself.
3. It installs Naimer Keyboard, as the Terminal install below does, and shows how far it has got. The model is 1.3 GB, so this takes a few minutes.
4. It then opens System Settings: turn on **Naimer Keyboard** in the list (macOS may ask for your password; step 2 of the Terminal install has the details). The installer says when it is done.
5. Double-tap the right Option key. The menu bar shows **N…** while the model loads, then **N**.

### Install in Terminal

1. In Terminal, run:

   ```
   git clone https://github.com/jackn11/naimer-keyboard.git
   cd naimer-keyboard
   ./install.sh
   ```

   If macOS offers to install the command line developer tools, accept, and run the commands again. Its window can open behind Terminal, with only an icon in the Dock.
2. The installer opens System Settings. Turn on **Naimer Keyboard** in the list.
   - The page is Privacy & Security > Accessibility. It may be called Device Control and Data Access instead.
   - macOS may also show its own message that Naimer Keyboard "would like to control this Mac and access your data". It can open behind System Settings, and it can stay open after you turn the switch on.
   - Soon after the installer ends, two notices saying that something "can run in the background" may come up over the switch and stay until closed: close them first, or the click opens Login Items & Extensions instead.
3. Double-tap the right Option key. The menu bar shows **N…** while the model loads, then **N**.

## More

- [Typing](docs/TYPING.md)
- [What it needs](docs/INSTALL.md#what-it-needs)
- [Accuracy and speed](docs/ACCURACY.md)
- [Commands](docs/COMMANDS.md)
- [Updates](docs/COMMANDS.md#updates)
- [Privacy](PRIVACY.md)
- [Problems](docs/PROBLEMS.md)
- [What the installer puts on your Mac](docs/INSTALL.md#what-the-installer-puts-on-your-mac)
- [Uninstall](docs/INSTALL.md#uninstall)
- [How Naimer Keyboard works](docs/HOW_IT_WORKS.md)
- [How a release is made and checked](docs/TESTING.md)

## Built with Llama

The keyboard's language model is Meta's Llama 3.2 1B, converted to 8 bits so that it runs on your Mac; nothing was trained on top of it. Llama 3.2 is licensed under the Llama 3.2 Community License, Copyright © Meta Platforms, Inc. All Rights Reserved. Its license (`LICENSE`) and notice (`NOTICE`) are installed beside it, and its use is subject to Meta's [acceptable use policy](https://www.llama.com/llama3_2/use-policy).

Beside the model, the keyboard uses lists made from public data: website addresses, word frequencies, misspellings, a dictionary and typing-slip rates. Their sources and licences are in [THIRD_PARTY.md](THIRD_PARTY.md).

## License

Naimer Keyboard's code is under the [PolyForm Noncommercial License 1.0.0](LICENSE): you may use, change and share it for any non-commercial purpose. Required Notice: Copyright Jack Naimer. The model and the lists keep their own licences, listed in [THIRD_PARTY.md](THIRD_PARTY.md); the typing-slip rates' source, the 136M Keystrokes data set, is for non-commercial use only.

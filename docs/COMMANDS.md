# Commands

The `naimer-keyboard` command is in `~/.local/bin` (add that folder to your PATH, or type `~/.local/bin/naimer-keyboard`):

```
naimer-keyboard status                   on or off, version, permission, layout, learning, updates, text on screen
naimer-keyboard on | off                 switch the keyboard on or off (or the N in the menu bar, or double-tap the right Option key)
naimer-keyboard update                   install the newest release now (the keyboard goes off and on again by itself)
naimer-keyboard updates on | off         install new releases by itself (on by default)
naimer-keyboard learning show            what it learned from your typing: how many lines, the newest ones, where the slip rates are
naimer-keyboard learning on | off        learn from your typing, or stop it and use nothing kept (on by default)
naimer-keyboard learning delete          delete everything it learned from your typing
naimer-keyboard screen-text on | off     read, or stop reading, the text shown above the box you type in and, with the exceptions PRIVACY.md lists, the box's own text (on by default)
naimer-keyboard layout qwerty | norman   the layout your fingers type on (QWERTY by default)
naimer-keyboard keys 26 | 10             every letter on its own key, with typos still corrected, or the ten home keys (or tap the right Option key three times)
naimer-keyboard hand right | left | both  type with one hand: each key of that half also stands for its mirror key
naimer-keyboard logs                     where the logs are, and their newest lines
naimer-keyboard quit                     quit it until your next login and free the memory its model uses
naimer-keyboard uninstall                remove the keyboard and everything it kept
```

## Updates

The keyboard updates itself, unless you run `naimer-keyboard updates off`. About once a day it checks this repository for a new release and installs it without asking: only a release with a higher version, and only when its signature matches the key that came with your copy. `naimer-keyboard update` installs the newest release at once.

While you are typing with the keyboard on, a new release waits until the keyboard is off or the Mac has had no key press, click or mouse move for 5 minutes (checked every hour); the keyboard is then switched on again by itself.

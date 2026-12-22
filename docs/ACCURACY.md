# Accuracy and speed

The ten keys, measured on release 1.0.20 as a new install runs it: its own settings and model, the QWERTY layout, nothing typed before. The text is public and the keyboard was never tuned on it: 600 messages (8,195 words, 43,470 characters), typed key by key. 300 are sentences from the Aalto typing study (174 different ones) and 300 are Reddit comments. A word counts as right only when it is exactly the word in the text, capitals and marks included.

With every key hit right, 99.5% of the characters were right with a short pause before Return: the text on screen was 215 changes away from the 43,470 characters meant. 8,057 of the 8,195 words were right with the pause (98.3%), and 8,041 with Return pressed straight away (98.1%). 494 of the 600 messages had no wrong word with the pause, 480 without it. Just after their space, 211 of 7,595 words were wrong; the words typed after them put some of those right.

Of the 138 words wrong with the pause, 71 are not in an English dictionary: names, slang, short forms and misspellings in the text. Of the 7,853 words that are in one, 7,787 were right (99.1%).

With the slips real people made on ordinary keyboards in 99 of the same 8,195 words (a wrong key, one missed or too many, two swapped), 8,034 words were right with the pause (98.0%) and 8,015 without it. 80 of the 99 words with a slip came out right. 479 of the 600 messages had no wrong word with the pause, 464 without it.

With your own earlier text in front, measured on other public text, the SWE-chat data set: 947 messages (13,714 words) that 9 people typed to coding assistants, every key hit right. Each had typed at least 6,000 words before, and the newest 1,000 to 1,200 of those stood in front when the keyboard started. 13,552 words were right with the pause (98.8%), 13,534 without it, and 99.7% of the characters were right with the pause. 812 of the 947 messages had no wrong word with the pause. The same messages as a new install, with nothing typed before: 13,305 words right with the pause (97.0%), and the text on screen 768 changes away from the 76,678 characters meant (98.9% right). These messages were also used while the keyboard was being developed.

Release 1.0.21 adds names from your contacts. With no names given, it showed the same text at every key of the 42 of the 600 messages it was checked on. All these runs were made on a Linux machine with a GPU, not on a Mac, and without the limit on the time a key may take; with the limit on, 30 of the messages gave the same counts of wrong words.

With 26 keys, on 156 lines from the same typing study: 743 of 744 words typed right stayed right, and of 498 words in lines with real people's slips 463 were right with a short pause before Return, against 416 as typed.

Measured: on an M5 Max 95% of keys show within 23 ms, on an M2 95% within 89 ms. Not measured on an M1 but calculated, slowing the M5 Max down to an M1's speed: 95% within about 0.12 s.

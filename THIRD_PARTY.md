# Third-party material

Naimer Keyboard's own code is under the PolyForm Noncommercial License 1.0.0 ([LICENSE](LICENSE)). Everything below keeps its own licence.

## In the releases

**The language model.** Built with Llama. Meta's Llama 3.2 1B, converted to 8 bits for MLX, with nothing trained on top of it; it is the release `llama-3.2-1b-8bit` of this repository. Llama 3.2 is licensed under the Llama 3.2 Community License, Copyright © Meta Platforms, Inc. All Rights Reserved. The license (`LICENSE`) and the notice (`NOTICE`) are part of that release and are installed beside the model. Its use is subject to Meta's [acceptable use policy](https://www.llama.com/llama3_2/use-policy).

**The lists beside the decoder** (in the runtime of each release; their checksums are in [docs/DATA.md](docs/DATA.md), and each file names its sources: in its first lines, or in `source` inside the slip tables):

| File | What | Made from | Licence |
|---|---|---|---|
| `homerow/sentence/sites.txt` | about 47,000 common website addresses, for a browser's address bar | Google's [Chrome UX Report](https://developer.chrome.com/docs/crux) (November 2026), in the order of the [Majestic Million](https://majestic.com/reports/majestic-million), without the adult sites of [StevenBlack's hosts list](https://github.com/StevenBlack/hosts) | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) (Chrome UX Report), [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/) (Majestic Million), MIT (hosts list) |
| `homerow/sentence/first_parts.txt` | how often each first part of an address (`docs`, `shop`) begins a host | the Chrome UX Report | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) |
| `data/words.tsv` | how often words are written | [FineWeb](https://huggingface.co/datasets/HuggingFaceFW/fineweb), [WildChat-4.8M](https://huggingface.co/datasets/allenai/WildChat-4.8M), [Hacker News](https://huggingface.co/datasets/open-index/hacker-news) and [GitHub issues](https://huggingface.co/datasets/open-index/open-github-issues) | contains information from these sets, made available under the [ODC Attribution License](https://opendatacommons.org/licenses/by/1-0/) |
| `homerow/sentence/contractions.tsv` | contractions typed without their apostrophe, with how often | WildChat-4.8M | ODC Attribution License |
| `homerow/sentence/misspelled.tsv` | common misspellings and the words they stand for, with how often | [codespell](https://github.com/codespell-project/codespell)'s list (a derivative work of English Wikipedia), with shares counted in WildChat-4.8M | [CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/), as codespell's list |
| `homerow/sentence/dictionary.txt` | the words of a dictionary | the American English list of [SCOWL](http://wordlist.aspell.net/), Copyright 2000-2011 by Kevin Atkinson | SCOWL's copyright and permission notices, in `dictionary.COPYRIGHT` beside it |
| `homerow/sentence/sliptab.json` | how often each key is mistyped, by its column and place in the word | the [136M Keystrokes data set](https://userinterfaces.aalto.fi/136Mkeystrokes/) (Dhakal, Feit, Kristensson and Oulasvirta, ["Observations on Typing from 136 Million Keystrokes"](https://doi.org/10.1145/3173574.3174220), CHI 2018, Aalto University), counted from 82,674 of its typists (the accuracy numbers in [docs/ACCURACY.md](docs/ACCURACY.md) use others); the space bar's rates from WildChat-4.8M | the 136M Keystrokes data set: "free to use ... for non-commercial use in your own research or projects with attribution to the authors"; the space bar's rates: ODC Attribution License |
| `homerow/sentence/slipctx.npz` | the same slips by context (the keys typed before, the pace): counts and fitted strengths only, no text | the 136M Keystrokes data set | as above |
| `homerow/sentence/sliptab-all.json`, `sliptab-left.json`, `sliptab-right.json` and `slipctx-all.npz`, `slipctx-left.npz`, `slipctx-right.npz` | the two tables above, counted for 26 keys and for one hand | as above | as above |
| `homerow/sentence/slipspace.json`, `slipstay.json`, `slipwhich.json`, `slipgap.json` and `sliporder.json` | the space bar's slips, how many slips are still there when a word is finished, which key a slip hits, the time between keys around a slip, and how often two keys that land close together came the other way round or were one too many: counts and shares only, no text | the 136M Keystrokes data set | as above |

Because the typing-slip rates may be used only for non-commercial purposes, Naimer Keyboard as a whole is for non-commercial use.

## Downloaded by the installer

These are not part of this repository or its releases: the installer downloads them, and the updater when a release needs new ones, from their own public sources, each checked against a pinned checksum or hash.

| What | From | Licence |
|---|---|---|
| [uv](https://github.com/astral-sh/uv) 0.13.14, which installs Python and the packages | its release on GitHub | Apache 2.0 or MIT |
| Python 3.12 | uv's builds of [python-build-standalone](https://github.com/astral-sh/python-build-standalone) | the Python Software Foundation License |
| [MLX](https://github.com/ml-explore/mlx) and mlx-metal 0.32.5, which run the model | the Python Package Index | MIT |
| [NumPy](https://numpy.org) 2.5.5 | the Python Package Index | BSD 3-Clause |
| [tokenizers](https://github.com/huggingface/tokenizers) 0.23.3 | the Python Package Index | Apache 2.0 |

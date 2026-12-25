# OmniDive

Tell your iPhone what to do, and watch it happen. OmniDive is a modified version of
[Stardive](https://github.com/DanielOu1208/stardive) by Daniel Ou, for **iOS 18 and later**, including
iPhones without a Dynamic Island. It is experimental, and not made or endorsed by Stardive's author.

What it adds: a Claude API key, your own voice server, spoken replies, a voice screen with 63 animated
eyes that also set the app's colours, a camera so it can see what you see, follow-up questions, a memory
of what you tell it about yourself (kept on the iPhone, sent to your AI model with each request), quick
commands, long tasks that keep going (such as a game against the computer), a mode that
listens only after "Musa", commands in English or Arabic, and starting from Back Tap, Shortcuts or a widget.

Since 1.5.0 it is the same app as [NanoDive](https://github.com/dragonemprorx90/nanodive), under its own name: it
opens apps by name at once, has a guide to iOS 18 and popular apps (159 pages, of which the AI gets the few that fit), a
Speed page, and an optional live call to ChatGPT, taken from
[Skydive for iOS](https://github.com/JuanQuenga/skydive-ios). That call is unofficial, needs a ChatGPT plan with Skydive, and
sends the microphone and the whole screen to OpenAI while it runs.

## Install with SideStore

1. In SideStore, open **Sources**, tap **+** and paste:
   `https://raw.githubusercontent.com/dragonemprorx90/omnidive/main/apps.json`
2. Install **OmniDive**. New versions then show up in SideStore as updates.
3. Add the runner's own source the same way and install **iCTRL Runner**, which does the tapping:
   `https://raw.githubusercontent.com/dragonemprorx90/omnidive/main/runner.json`
   It needs the Developer Disk Image, mounted again after every restart;
   [iCTRL's guide](vendor/iCTRL/README.md) explains how.
4. Add your key in OmniDive's Settings.

Use it only on your own phone. It can tap, type and send as you; risky actions wait three seconds by default.

## Build and release

[Stardive's README](docs/STARDIVE.md) covers how it works and building from source.
`tools/release.sh 1.0.1 "What changed"` builds the IPA and updates `apps.json`; add `--publish` to release it.
`tools/runner.sh 1.1.0 "What changed"` does the same for the runner and `runner.json`.

## License

[Apache License 2.0](LICENSE), see [NOTICE](NOTICE). The eye designs follow Naruto, which belongs to its
owners; this is an unofficial fan project.

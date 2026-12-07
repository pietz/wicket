# Contributing

Wicket is in beta and changes quickly. Bug reports and ideas help most right now.

## Report a bug or suggest something

Open an [issue](https://github.com/pietz/wicket/issues). Check [ISSUES.md](ISSUES.md) for known problems and [ROADMAP.md](ROADMAP.md) for planned work first. For a bug, include your Wicket and macOS versions, the steps, and the relevant part of `/Applications/Wicket.app/Contents/MacOS/Wicket --diagnose`. Report security problems privately: see [SECURITY.md](SECURITY.md).

## Write an extension

Most new features belong in an extension, not in the app. Your own extensions live in `~/.config/wicket/extensions/` and need no change to this repository: ask the agent to write one, or follow the [extension contract](Sources/WicketApp/Resources/extension-contract.md). To propose one for the official catalog, open an issue first.

## Change the code

Open an issue before a pull request, so the design is agreed before you write it. [docs/design.md](docs/design.md) has the building blocks and the questions every new feature answers.

```sh
git config core.hooksPath Scripts/hooks   # once per clone: runs the check when you commit Swift
Scripts/build-app.sh                      # builds build/Wicket Dev.app, which runs beside an installed Wicket
Scripts/check.sh                          # build with warnings as errors, tests, format lint
```

`Scripts/check.sh` must pass before a commit. The rules in [AGENTS.md](AGENTS.md) apply to people and coding agents alike: keep changes small, delete what a change supersedes, and update the docs and tests it touches in the same change.

## License

Contributions are licensed like the files they change: [GPL-3.0-only](LICENSE) for Wicket and its official extensions, [MIT](Sources/WicketApp/Resources/LICENSE-MIT.txt) for the extension contract and examples.

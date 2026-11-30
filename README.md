# Pulldown

Pulldown imports photos and videos stored on a USB-connected iPhone into a "Pulldown Library" folder on a drive you choose, indexes them, lets you browse them, and frees iPhone space after verified, confirmed deletion.

## Requirements

- macOS 14 or later
- Swift 6 Command Line Tools (Xcode is not needed)

## Setup

Install the git hooks (they add sequential commit numbers):

```sh
scripts/install-hooks.sh
```

## Build, test, run

```sh
swift test               # run the test suite
scripts/bundle.sh        # build build/Pulldown.app
open build/Pulldown.app  # launch the app
```

## Progress

```sh
git log --oneline
git tag -n
```

## Status

Early development. Full documentation will follow.

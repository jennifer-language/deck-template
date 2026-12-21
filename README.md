# @myscope/mydeck

[![test](https://github.com/jennifer-language/deck-template/actions/workflows/test.yml/badge.svg)](https://github.com/jennifer-language/deck-template/actions/workflows/test.yml)
[![Documentation](https://img.shields.io/badge/docs-github%20pages-blue)](https://jennifer-language.github.io/deck-template/)
[![release](https://img.shields.io/github/v/release/jennifer-language/deck-template)](https://github.com/jennifer-language/deck-template/releases/latest)

One short paragraph: what this deck does for a
[Jennifer](https://jennifer-lang.dev/) program.

**[Documentation](https://jennifer-language.github.io/deck-template/)**

## Install

```sh
jvc add @myscope/mydeck
```

This vendors the deck to `vendor/<scope>/mydeck/`. Without `jvc`, unpack the
`src/` subtree of a release archive (`<scope>-mydeck-<version>.tar.gz`) there.

## Usage

```jennifer
import "@myscope/mydeck/" as mydeck;

io.printf("%s\n", mydeck.greet("Ada"));
```

## Requirements

Jennifer 0.29.0 or newer. List what the deck needs at run time (network, a
binary on PATH, a database) and whether it runs on `jennifer-tiny`.

## Development

```sh
tools/check-all.sh                   # the full gate, as CI runs it
jennifer test src/mydeck_test.j      # the test overlay
tools/check-docs.sh                  # docs against the code
tools/pack.sh dist                   # build the release archive
```

## Licence

LGPL-3.0-only, see [LICENSE](LICENSE). Copyright (C) 2026 mplx &lt;mplx@jennifer-lang.dev&gt;.

`tools/check-headers.sh` checks every source file's SPDX header against
`deck.toml`.

## Trademarks

<!-- Name the third-party brands the deck works with and their owners, put ™ after the first prose use of each brand in every doc (never in code, URLs or headings), or delete this section if the deck names none. -->

Brand™ and Product™ are trademarks of Owner Inc. Other product and company
names may be trademarks of their respective owners. They are used only to
identify the products this deck works with. This deck is an independent
project, not affiliated with, sponsored or endorsed by Owner Inc.

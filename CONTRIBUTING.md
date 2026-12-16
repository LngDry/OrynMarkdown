# Contributing

Thank you for helping. Bug reports, questions and pull requests are all
welcome.

## Reporting a problem

Open an issue with:

- the Markdown that renders wrong, as text (a minimal piece is best);
- whether it happens while streaming, on the finished text, or both;
- what you expected and what you see, with a screenshot if it helps;
- the OrynMarkdown version, iOS version and device or simulator.

Please leave out anything private: rewrite the text so it keeps the same
shape (the same lists, tables, code or formulas) without the content.

## Pull requests

OrynMarkdown is developed inside the Oryn app's repository and exported
here for each release, so this repository is a copy, not where changes are
made. A pull request is still the best way to propose a change: it will be
reviewed here, applied to the source with you credited as co-author, and
arrive in the next release. The pull request is then closed with a link to
that release rather than merged.

Before opening one:

- Keep it to one change, with a test that fails without it.
- Run the package tests on an iOS 26.5 simulator:

  ```sh
  xcodebuild test -scheme OrynMarkdown-Package \
    -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
  ```

- A change to how text is drawn while streaming has to keep the streaming
  contract: nothing already on screen may be taken back, and the finished
  rendering must equal rendering the complete text from scratch. The
  snapshot and streaming tests check both.

By contributing you agree that your contribution is licensed under the MIT
License, like the rest of the project.

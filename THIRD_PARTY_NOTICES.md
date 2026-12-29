# Third-party notices

This file records third-party components directly used by the app. It carries the copyright
notice and license text of each one, or names the bundled file that does. The authoritative
license text is included with each component at its upstream source.

## Application assets

- Dracula / Alucard, Catppuccin and Nord palette adaptations: MIT License. See
  [`PaletteLicenses.txt`](PaletteLicenses.txt) for copyright notices and the full license text.

## Swift Package Manager dependencies

The application uses Sentry Cocoa through Swift Package Manager, starting at version 9.24.0.
The version in use is pinned in
`Verdi/Verdi.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.
Sentry is licensed under the MIT License; the package source contains its third-party notices.

| Package | Version requirement | License | Upstream license |
| --- | --- | --- | --- |
| sentry-cocoa | from 9.24.0 | MIT | [LICENSE](https://github.com/getsentry/sentry-cocoa/blob/main/LICENSE.md) |

Recheck upstream license files when updating dependencies; a source package can contain
additional third-party notices of its own.
Apple platform frameworks and system fonts are supplied by Apple and are not separately vendored
by this project.

### Sentry Cocoa

The text below is the `LICENSE.md` file of the sentry-cocoa package.

```text
The MIT License (MIT)

Copyright (c) 2015 Sentry

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

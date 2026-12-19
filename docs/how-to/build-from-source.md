# Build MD Preview from source

This guide builds the renderer and the macOS app from a clone of the
repository. The result is an unsigned app. To load its Quick Look extension in
Finder, sign and install it afterwards with
[Sign and install a local build](sign-and-install-a-local-build.md).

## Before you start

You need:

- A Mac with a current Xcode. CI builds with the latest stable Xcode on macOS 15
  and macOS 26. The app you build runs on macOS 13 or later. The renderer alone
  builds on any system that runs Node.js.
- Node.js 22.12 or later, and npm. The repository's `.nvmrc` pins the Node.js
  major version.
- XcodeGen.

Install XcodeGen with Homebrew:

```sh
brew install xcodegen
```

No Apple Developer account is needed to build or test.

## Get the source

```sh
git clone https://github.com/openadviser/mdpreview.git
cd mdpreview
```

If you use nvm, switch to the pinned Node.js version:

```sh
nvm use
```

## Build the renderer

The renderer in `shared/` produces the web bundle that the app and the Quick
Look extension load. Build it first; the app build copies it into the
extension and fails if it is missing.

```sh
cd shared
npm ci
npm run build
cd ..
```

`npm run build` regenerates the third-party license file, copies the KaTeX
stylesheet and fonts into `shared/themes` and the Mermaid script into
`shared/assets`, and writes the bundle to `shared/dist/web`. These copied files
are committed, so a dependency update shows up as a change to them.

## Generate the Xcode project

The Xcode project is generated from `apple/project.yml` and is not committed.

```sh
cd apple
xcodegen generate
```

Run `xcodegen generate` again whenever `apple/project.yml` changes. Make
project changes in `apple/project.yml`, not in the generated project.

## Build the app

From `apple/`:

```sh
xcodebuild -project mdpreview.xcodeproj -scheme mdpreview \
  -configuration Debug -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

The app is written to:

```text
apple/build/Build/Products/Debug/MD Preview.app
```

For a Release build, use `-configuration Release`. The app is then at
`apple/build/Build/Products/Release/MD Preview.app`.

A build phase copies `shared/dist/web` into the extension at
`MD Preview.app/Contents/PlugIns/PreviewExtension.appex/Contents/Resources/web`,
without source maps. After changing renderer code, run `npm run build` in
`shared/` again before rebuilding the app.

## Try the renderer in a browser

To see renderer changes without building the app:

```sh
cd shared
npm run dev
```

Open `http://localhost:4173/__dev_harness.html`. The page runs the same viewer
that the Quick Look extension uses, with a sample document and controls for
**Preview**, **Source**, theme, and light or dark appearance. Set the `PORT`
environment variable to use another port. Edit the sample in
`shared/dev/harness.html`.

Relative images and `![[embeds]]` do not load in the harness, because only the
native app can read local files.

## Next steps

- Load the build in Quick Look:
  [Sign and install a local build](sign-and-install-a-local-build.md).
- Check your changes: [Run the tests](run-the-tests.md).
- Learn how the parts fit together:
  [Architecture](../explanation/architecture.md).
- Before opening a pull request, read [CONTRIBUTING.md](../../CONTRIBUTING.md).

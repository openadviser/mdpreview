# Privacy

MD Preview is designed to work locally and offline.

## Data collection

MD Preview does not collect, transmit, sell, or share personal data. It contains
no analytics, advertising, telemetry, crash-reporting SDK, or user account system.

## Documents and settings

- Markdown documents and sibling assets are read locally to render previews.
- Edited documents and exports are written only to locations selected by the user.
- Preferences and the Quick Look-to-app handoff are stored locally in the app's
  App Group container.
- The built-in Self-Test reports local diagnostic information only when the user
  explicitly copies and shares it.

## Network access

The preview renderer uses bundled assets and blocks network requests. Clicking a
permitted external link may ask macOS to open the user's default browser; MD Preview
does not receive the resulting browsing activity.

## Third-party services

Installing through Homebrew, downloading from GitHub, or reporting an issue uses
those services under their own privacy policies. Those interactions happen outside
the MD Preview application.

## Questions

Privacy questions may be opened as a repository issue when they do not contain
sensitive information. Security-sensitive concerns must follow [SECURITY.md](SECURITY.md).

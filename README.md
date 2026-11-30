# BookReader

A manga-first e-book reader for iPhone, built with SwiftUI for iOS 26 and designed to grow into iPhone Duo support.

- Import CBZ/ZIP, PDF, fixed-layout EPUB and image folders from Files, other apps, a watched folder, or a computer (Files › On My iPhone › BookReader).
- Series and volumes matched on AniList, with per-volume covers and "volumes out so far" from MangaDex.
- Right-to-left reader with page curl, landscape spreads, long-strip mode, page grid, bookmarks and Live Text look-up.
- Optional AniList sync (volumes read, status, score), Komga/Kavita/OPDS home servers, Spotlight and Siri shortcuts.

## Building without a Mac

GitHub Actions (`.github/workflows/build.yml`) generates the Xcode project from `project.yml` with XcodeGen, builds an **unsigned** `BookReader.ipa`, runs the tests and saves simulator screenshots. Download the IPA from the run's artifacts (or from a release for `v*` tags) and sideload it, for example with iLoader.

AniList sign-in needs a client ID: create an API client at https://anilist.co/settings/developer with redirect URL `bookreader://anilist`, then set it as the repository variable `ANILIST_CLIENT_ID`.

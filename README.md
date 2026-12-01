# Stillhere

Offline AI chat, emergency guides and maps for Mac, Windows and iPhone. Sold at www.stillhereoffline.com.

## Layout

```
apps/                 the products
  website/            Next.js site: marketing, Stripe checkout, download delivery (Vercel root directory)
  desktop/
    server/           Python server for Mac and Windows: chat, library search, maps, user documents
    mac/              Swift launcher, build.sh (dev / release), DMG + notarization
    windows/          launcher, PyInstaller + Inno Setup build, smoke test (built by GitHub Actions)
    MAPS_URL          where release builds download state maps (shared by Mac and Windows)
  ios/                Xcode project; reimplements the server's API in Swift
packages/             building blocks every app ships
  ui/                 the chat / sources / maps interface (HTML, JS, vendored MapLibre)
  library/            Final_Sources/ (the guides) + library.sqlite (the built search index)
tools/                build steps that produce files but don't ship
  maps/               state map + place-search builder (output goes to R2)
  release/            R2 upload script (installers, maps)
docs/                 reports, curation, marketing plans, archive
```

Brand and marketing images live outside the repo, in `~/Desktop/Projects/Apps/Stillhere-assets/`.

## Common commands (run from the repository root)

```sh
app-venv/bin/python apps/desktop/server/server.py 8765        # dev server, needs Ollama
app-venv/bin/python apps/desktop/server/build_index.py        # rebuild packages/library/library.sqlite
zsh apps/desktop/mac/build.sh                                  # dev Mac app
zsh apps/desktop/mac/build.sh release                          # signed, notarized DMG
npm --prefix apps/website run dev                              # website
node --env-file=tools/release/r2.env tools/release/r2-upload.mjs file <path> <key>
```

The Windows installer is built by `.github/workflows/windows.yml` on pushes that touch the desktop server, the Windows app or `packages/`.

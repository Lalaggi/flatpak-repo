# lalaggi-flatpak — self-hosted Flatpak repo

A maintainable, from-scratch rebuild of a personal Flatpak repository. It builds
a handful of apps from their source repos and produces a static OSTree repo you
can host anywhere (Cloudflare R2 recommended, Codeberg Pages also supported).

## Concept

A Flatpak repo is just a directory of static files (the OSTree repo) served over
HTTPS. Users add it as a remote via a single `.flatpakrepo` file — no manual GPG
import needed when the repo is signed.

```
apps.toml   ->  build.sh  ->  ./repo/  ->  publish.sh  ->  R2 / Codeberg Pages
 (what to        (build +        (static        (upload to
  build)         export)         OSTree repo)    static host)
```

## Files

| File             | Purpose                                                        |
|------------------|----------------------------------------------------------------|
| `apps.toml`      | The only thing you edit day-to-day: which apps to build.       |
| `build.sh`       | Clone/build/export every app, finalize the repo, make the install file. |
| `publish.sh`     | Upload `./repo` to R2 or a Codeberg Pages branch.              |
| `flatpak-repo.pub.asc` | Public GPG key (embedded into the install file when signing). |

The built `./repo/` directory is gitignored and never committed — only the
scripts and `apps.toml` live in git.

## Add an app

Append a block to `apps.toml`:

```toml
[apps.myapp]
id = "com.example.myapp"
git = "https://gitlab.com/Lalaggi/myapp.git"   # or: source = "../myapp" for a local checkout
ref = "main"
manifest = "pkgs/flatpak/com.example.myapp.json"
```

Then rebuild. That's it.

## Build

```bash
./build.sh                 # all apps
./build.sh --app velox     # just one
```

GPG signing is automatic if your keyring has the repo key; otherwise the repo is
built unsigned (users pass `--no-gpg-check`). Force/disable with `--sign` /
`--no-sign`. The generated install file lands at `repo/lalaggi-flatpak.flatpakrepo`.

## Publish

### Cloudflare R2 (recommended)

1. Make an R2 bucket, enable **public access**, and point a Cloudflare DNS record
   at it (e.g. `flatpak.lalaggi.xyz`).
2. Set `base_url` in `apps.toml` to that URL, then:

```bash
export R2_ACCOUNT_ID=... R2_BUCKET=... R2_ACCESS_KEY_ID=... R2_SECRET_ACCESS_KEY=...
./build.sh
./publish.sh r2
```

### Codeberg Pages

The repo's `pages` branch is served by Codeberg Pages. Publish with:

```bash
./build.sh
./publish.sh codeberg
```

(Codeberg's uptime is "hit and miss", hence R2 is the recommended target.)

## Install (for users)

```bash
flatpak remote-add --if-not-exists lalaggi-flatpak \
  https://flatpak.lalaggi.xyz/lalaggi-flatpak.flatpakrepo
flatpak install lalaggi-flatpak com.github.lalaggi.velox
```

If the repo is unsigned, add `--no-gpg-check` to the `remote-add` command.

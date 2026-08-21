# flatpak-repo

A self-hosted Flatpak repository that builds apps from source and serves a static OSTree repo — host it on Cloudflare R2 or Codeberg Pages.

**Source:** [gitlab.com/Lalaggi/flatpak-repo](https://gitlab.com/Lalaggi/flatpak-repo)

## Concept

A Flatpak repo is just static files (the OSTree repo) served over HTTPS. Users add it via a single `.flatpakrepo` file — no manual GPG import when the repo is signed.

```
apps.toml  →  build.sh  →  ./repo/  →  publish.sh  →  R2 / Codeberg Pages
(what to       (build +       (static       (upload to
 build)        export)        OSTree)       static host)
```

## Files

| File | Purpose |
|------|---------|
| `apps.toml` | Which apps to build (the only file you edit day-to-day) |
| `build.sh` | Clone/build/export each app, finalize the repo, generate the install file |
| `publish.sh` | Upload `./repo` to R2 or a Codeberg Pages `pages` branch |
| `flatpak-repo.pub.asc` | Public GPG key (embedded into the install file when signing) |

`./repo/` is gitignored — only scripts and `apps.toml` live in git.

## Adding an App

Append to `apps.toml`:

```toml
[apps.myapp]
id = "com.example.myapp"
git = "https://gitlab.com/Lalaggi/myapp.git"   # or: source = "../myapp"
ref = "main"
manifest = "pkgs/flatpak/com.example.myapp.json"
```

Then rebuild.

## Build

```bash
./build.sh                 # all apps
./build.sh --app velox     # just one
```

GPG signing is automatic if your keyring has the repo key; otherwise the repo is built unsigned (users pass `--no-gpg-check`). Force with `--sign` / `--no-sign`. The install file lands at `repo/lalaggi-flatpak.flatpakrepo`.

## Publish

### Cloudflare R2 (recommended)

1. Create an R2 bucket with public access and point a DNS record at it (e.g. `flatpak.lalaggi.xyz`).
2. Set `base_url` in `apps.toml`, then:

```bash
export R2_ACCOUNT_ID=... R2_BUCKET=... R2_ACCESS_KEY_ID=... R2_SECRET_ACCESS_KEY=...
./build.sh
./publish.sh r2
```

### Codeberg Pages

```bash
./build.sh
./publish.sh codeberg
```

The `pages` branch is served by Codeberg Pages (uptime is hit-and-miss, so R2 is recommended).

## Install (for users)

```bash
flatpak remote-add --if-not-exists lalaggi-flatpak \
  https://flatpak.lalaggi.xyz/lalaggi-flatpak.flatpakrepo
flatpak install lalaggi-flatpak com.github.lalaggi.velox
```

If the repo is unsigned, add `--no-gpg-check` to `remote-add`.

## Reporting Issues

https://gitlab.com/Lalaggi/flatpak-repo/-/issues

## License

GPL-3.0 — see [LICENSE](LICENSE).

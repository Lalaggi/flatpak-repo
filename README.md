# flatpak-repo

Central Flatpak repository for Lalaggi apps — add it once and install/update any app from it.

**Source:** [gitlab.com/Lalaggi/flatpak-repo](https://gitlab.com/Lalaggi/flatpak-repo)

## Install

Add the repository:

```bash
flatpak remote-add --if-not-exists lalaggi-flatpak https://flatpak.lalaggi.xyz/lalaggi-flatpak.flatpakrepo
```

Then install any app from the repo:

```bash
flatpak install lalaggi-flatpak xyz.lalaggi.semitone    # music player
flatpak install lalaggi-flatpak xyz.lalaggi.velox        # media downloader
flatpak install lalaggi-flatpak xyz.lalaggi.ariagui      # aria2 frontend
flatpak install lalaggi-flatpak xyz.lalaggi.streamline   # video transcoder
flatpak install lalaggi-flatpak xyz.lalaggi.wayclicker   # Wayland auto-clicker
```

Update everything later with:

```bash
flatpak update
```

To remove the repo:

```bash
flatpak remote-delete lalaggi-flatpak
```

> The `.flatpakrepo` embeds the public key and sets `GPGVerify` automatically when the repo is signed, so no manual key import is needed. For an unsigned local build, use `flatpak remote-add --no-gpg-verify ...`.

## Available Apps

| App | ID | Source |
|-----|----|--------|
| Semitone | `xyz.lalaggi.semitone` | [gitlab.com/Lalaggi/semitone](https://gitlab.com/Lalaggi/semitone) |
| Velox | `xyz.lalaggi.velox` | [gitlab.com/Lalaggi/Velox](https://gitlab.com/Lalaggi/Velox) |
| AriaGUI | `xyz.lalaggi.ariagui` | [gitlab.com/Lalaggi/ariagui](https://gitlab.com/Lalaggi/ariagui) |
| Streamline | `xyz.lalaggi.streamline` | [gitlab.com/Lalaggi/Streamline](https://gitlab.com/Lalaggi/Streamline) |
| WayClicker | `xyz.lalaggi.wayclicker` | [gitlab.com/Lalaggi/WayClicker](https://gitlab.com/Lalaggi/WayClicker) |

Apps are built from source via `flatpak-builder` and published as a static OSTree repo.

## For Maintainers

### How it works

```
apps.toml  →  build.sh  →  ./repo/  →  publish.sh  →  Cloudflare R2 / Codeberg Pages
(what to       (build +       (static       (upload static
 build)        export)        OSTree)       files over HTTPS)
```

The repo is just static files served over HTTPS at `https://flatpak.lalaggi.xyz/`. Users add it via the single `.flatpakrepo` file at `https://flatpak.lalaggi.xyz/lalaggi-flatpak.flatpakrepo` — no manual GPG import required when signed.

### Files

| File | Purpose |
|------|---------|
| `apps.toml` | Which apps to build and `base_url` (the only file you edit day-to-day) |
| `build.sh` | Clone/build/export each app, finalize the repo, generate `lalaggi-flatpak.flatpakrepo` |
| `publish.sh` | Upload `./repo` to R2 or a Codeberg Pages `pages` branch |
| `flatpak-repo.pub.asc` | Public GPG key (embedded into the `.flatpakrepo` when signing) |

`./repo/` is gitignored — only scripts and `apps.toml` live in git.

### Adding an App

Append to `apps.toml`:

```toml
[apps.myapp]
id = "com.example.myapp"
git = "https://gitlab.com/Lalaggi/myapp.git"   # or: source = "../myapp"
ref = "main"
manifest = "pkgs/flatpak/com.example.myapp.json"
```

Then rebuild.

### Build

```bash
./build.sh                 # all apps
./build.sh --app velox     # just one (repeatable)
```

GPG signing is automatic if your keyring has the repo key; otherwise the repo is built unsigned (users would need `--no-gpg-verify`). Force with `--sign` / `--no-sign`. The install file lands at `repo/lalaggi-flatpak.flatpakrepo`.

Override the served URL at build time:

```bash
REPO_URL=https://flatpak.lalaggi.xyz ./build.sh
# or
./build.sh --url https://flatpak.lalaggi.xyz
```

### Publish

#### Cloudflare R2 (recommended)

1. Create an R2 bucket with public access and point a DNS record at it (e.g. `flatpak.lalaggi.xyz`).
2. Set `base_url` in `apps.toml`, then:

```bash
export R2_ACCOUNT_ID=... R2_BUCKET=... R2_ACCESS_KEY_ID=... R2_SECRET_ACCESS_KEY=...
./build.sh
./publish.sh r2
```

#### Codeberg Pages

```bash
./build.sh
./publish.sh codeberg
```

The `pages` branch is served by Codeberg Pages (uptime is hit-and-miss, so R2 is recommended).

## Reporting Issues

https://gitlab.com/Lalaggi/flatpak-repo/-/issues

## License

MIT — see [LICENSE](LICENSE). The build scripts and repository metadata are MIT; each packaged application retains its own license.

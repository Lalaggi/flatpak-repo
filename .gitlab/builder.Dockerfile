FROM debian:trixie-slim
RUN apt-get update && apt-get install -y --no-install-recommends \
    flatpak flatpak-builder bubblewrap bash python3 git gnupg ca-certificates \
    elfutils desktop-file-utils shared-mime-info patch librsvg2-common ccache \
    && apt-get clean && rm -rf /var/lib/apt/lists/*
# Pre-add flathub remote (user-level will be configured at runtime, but prime the system)
RUN flatpak remote-add --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo || true

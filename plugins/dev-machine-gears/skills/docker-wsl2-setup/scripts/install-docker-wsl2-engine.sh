#!/usr/bin/env bash
# install-docker-wsl2-engine.sh
# Synopsis:  Installs rootless Docker engine in WSL2 with Compose and Buildx plugins.
# Usage:     bash install-docker-wsl2-engine.sh
# Requires:  Ubuntu/Debian WSL2 distro, internet access, sudo privileges.
# Part of the docker-wsl2-setup skill.
set -e

echo ""
echo "=========================================="
echo "  Docker Rootless Setup for WSL2"
echo "=========================================="
echo ""
echo "This script will:"
echo "  - Install rootless Docker"
echo "  - Install Docker Compose plugin"
echo "  - Install Docker Buildx plugin"
echo "  - Configure Docker daemon for TCP access from Windows host (0.0.0.0:2375)"
echo "  - Configure your shell environment (~/.bashrc, ~/.zshrc)"
echo "  - Create helper scripts (uninstall)"
echo ""
echo "WARNING: This setup uses unencrypted HTTP for Docker API access."
echo "This is suitable for development on a local machine only."
echo "For production use, proper TLS configuration is required."
echo ""
echo "Starting setup..."
echo ""

# Preflight: this script needs sudo, and every step below it depends on it.
# When launched non-interactively -- `wsl -d <distro> -- bash <script>` from an
# automation harness, a CI job, or any shell whose stdin is not a terminal --
# `sudo apt update` blocks forever on a password prompt nobody can answer, with
# no output at all. Fail loudly here instead of hanging.
if ! sudo -n true 2>/dev/null; then
    if [ ! -t 0 ]; then
        echo "ERROR: sudo needs a password, but this script is not running on a terminal." >&2
        echo "" >&2
        echo "It would hang forever at 'sudo apt update' with no output." >&2
        echo "Re-run it from an interactive WSL shell:" >&2
        echo "" >&2
        echo "    wsl -d <distro>" >&2
        echo "    bash $0" >&2
        echo "" >&2
        echo "Alternatively, pre-authenticate first, then re-run non-interactively:" >&2
        echo "    wsl -d <distro> -- bash -lc 'sudo -v'" >&2
        exit 1
    fi
    echo "This script needs sudo. You will be prompted for your password."
    sudo -v || { echo "ERROR: could not obtain sudo privileges." >&2; exit 1; }
fi

echo "Step 0: Installing prerequisites..."
sudo apt update
# slirp4netns is not optional in practice. RootlessKit picks its network driver at startup:
# slirp4netns if installed, else pasta, else vpnkit (see dockerd-rootless.sh, "Defaults to
# slirp4netns ... else vpnkit"). Without the package the fallback is vpnkit, whose DNS proxy
# answers an AAAA query for a name that has only A records with NXDOMAIN instead of an empty
# NOERROR. musl treats that as "host not found" and discards the A record, so every
# alpine-based container fails to resolve hosts that glibc and `nslookup` resolve fine --
# `npm ci` or `apk add` in a build dies with a bare "network" error while the same container
# resolves the name when asked directly. Installing it here keeps that fallback from ever
# being reached.
sudo apt install -y uidmap dbus-user-session ca-certificates curl gnupg lsb-release iptables slirp4netns

# Note: Some packages like curl may be marked as manually installed by apt to avoid accidental removal.
# This is normal and intentional to keep essential tools available.

echo "Step 1: Installing rootless Docker if not already installed..."
if [ ! -f "$HOME/bin/dockerd" ]; then
  curl -fsSL https://get.docker.com/rootless | sh

  # Fix PATH in docker.service to avoid issues with Windows paths containing spaces
  if [ -f "$HOME/.config/systemd/user/docker.service" ]; then
    sed -i "s|^Environment=PATH=.*|Environment=\"PATH=$HOME/bin:/sbin:/usr/sbin:/usr/local/sbin:/usr/local/bin:/usr/bin:/bin:/usr/games:/usr/local/games:/usr/lib/wsl/lib\"|" "$HOME/.config/systemd/user/docker.service"
    echo "Fixed PATH in docker.service to remove Windows paths with spaces."
  fi
else
  echo "Rootless Docker already installed, skipping installation."
fi

echo "Step 2: Enabling lingering for user..."
# Without lingering, systemd stops the per-user manager - and with it dockerd - as soon
# as the last login session ends, so the daemon would die whenever the WSL terminal or a
# one-shot `wsl.exe ...` command exits. Lingering starts the user manager at boot and
# keeps it running with no session attached.
sudo loginctl enable-linger "$USER"

echo "Step 3: Configuring Docker daemon for TCP socket (HTTP only)..."
mkdir -p ~/.config/systemd/user/docker.service.d
cat <<EOF > ~/.config/systemd/user/docker.service.d/override.conf
[Service]
Environment="DOCKERD_ROOTLESS_ROOTLESSKIT_PORT_DRIVER=builtin"
Environment="DOCKERD_ROOTLESS_ROOTLESSKIT_FLAGS=-p 0.0.0.0:2375:2375/tcp"
ExecStart=
ExecStart=$HOME/bin/dockerd-rootless.sh --experimental --host=unix:///run/user/%U/docker.sock --host=tcp://0.0.0.0:2375
EOF

# Hold dockerd until WSL has written a nameserver into /etc/resolv.conf. On WSL that file is a
# symlink to /mnt/wsl/resolv.conf, which WSL writes only once the VM's networking is up.
# RootlessKit starts slirp4netns sandboxed, with a root that holds only /etc and /run, so
# /mnt/wsl is invisible to it: slirp4netns takes its DNS server from resolv.conf once, at
# startup, and cannot re-read it later. If the lingering user manager starts dockerd before WSL
# writes the file -- a boot whose networking comes up late, such as the first one after a
# Windows feature update -- every lookup dockerd makes (image pulls) times out on 10.0.2.3 until
# the next restart, while containers' TCP and all name resolution outside Docker keep working.
# The wait gives up after 120 s so that an offline boot still gets a daemon. The quoted heredoc
# keeps `$$`, systemd's escape for a literal `$`, intact.
cat <<'EOF' > ~/.config/systemd/user/docker.service.d/wait-for-resolv-conf.conf
[Service]
TimeoutStartSec=180
ExecStartPre=/bin/sh -c 'i=0; while ! grep -qs "^nameserver" /etc/resolv.conf; do i=$$((i+1)); if [ $$i -ge 120 ]; then echo "no nameserver in /etc/resolv.conf after 120 s; starting dockerd anyway" >&2; exit 0; fi; sleep 1; done'
EOF

echo "Step 4: Starting rootless Docker daemon..."
systemctl --user daemon-reload
systemctl --user restart docker
systemctl --user enable docker

echo "Verifying Docker installation..."
export PATH="$HOME/bin:$PATH"
export DOCKER_HOST=unix:///run/user/$(id -u)/docker.sock
docker info
echo ""

echo "Running hello-world test container..."
docker run hello-world || echo "hello-world test skipped"

echo "Step 5: Installing Docker Compose plugin..."
# Create the Docker CLI plugins directory
mkdir -p ~/.docker/cli-plugins

# Determine the latest Docker Compose version
COMPOSE_VERSION=$(curl -fsSL https://api.github.com/repos/docker/compose/releases/latest | grep -Po '"tag_name": "\K.*?(?=")')
if [ -z "$COMPOSE_VERSION" ]; then
  echo "Warning: Could not determine latest Compose version. Using v2.24.0 as fallback."
  COMPOSE_VERSION="v2.24.0"
fi

# Download and install Docker Compose plugin
echo "Downloading Docker Compose $COMPOSE_VERSION..."
curl -fsSL "https://github.com/docker/compose/releases/download/${COMPOSE_VERSION}/docker-compose-linux-x86_64" -o ~/.docker/cli-plugins/docker-compose
chmod +x ~/.docker/cli-plugins/docker-compose

# Verify installation
if docker compose version > /dev/null 2>&1; then
  echo "Docker Compose installed successfully: $(docker compose version)"
else
  echo "Warning: Docker Compose installation may have failed. Please check manually."
fi
echo ""

echo "Step 6: Installing Docker Buildx plugin..."
# Determine the latest Buildx version
BUILDX_VERSION=$(curl -fsSL https://api.github.com/repos/docker/buildx/releases/latest | grep -Po '"tag_name": "\K.*?(?=")')
if [ -z "$BUILDX_VERSION" ]; then
  echo "Warning: Could not determine latest Buildx version. Using v0.12.0 as fallback."
  BUILDX_VERSION="v0.12.0"
fi

# Download and install Docker Buildx plugin
echo "Downloading Docker Buildx $BUILDX_VERSION..."
curl -fsSL "https://github.com/docker/buildx/releases/download/${BUILDX_VERSION}/buildx-${BUILDX_VERSION}.linux-amd64" -o ~/.docker/cli-plugins/docker-buildx
chmod +x ~/.docker/cli-plugins/docker-buildx

# Verify installation and set buildx as the default builder
if docker buildx version > /dev/null 2>&1; then
  echo "Docker Buildx installed successfully: $(docker buildx version)"

  # Create and use a buildx builder instance with multi-platform support
  docker buildx create --name multiplatform --driver docker-container --use --bootstrap 2>/dev/null || \
  docker buildx use multiplatform 2>/dev/null || \
  echo "Note: Buildx builder instance setup skipped (may already exist or need manual setup)"

  echo "Buildx is now configured as the default builder."
else
  echo "Warning: Docker Buildx installation may have failed. Please check manually."
fi
echo ""

echo "Step 7: Configuring shell environment..."
# Add Docker environment variables to shell rc files
for RC_FILE in ~/.bashrc ~/.zshrc; do
  if [ -f "$RC_FILE" ]; then
    # Remove old Docker entries if they exist
    sed -i '/# Docker rootless/d' "$RC_FILE"
    sed -i '/export PATH.*HOME\/bin/d' "$RC_FILE"
    sed -i '/export DOCKER_HOST=unix/d' "$RC_FILE"

    # Add new entries
    echo "" >> "$RC_FILE"
    echo "# Docker rootless configuration" >> "$RC_FILE"
    echo "export PATH=\"\$HOME/bin:\$PATH\"" >> "$RC_FILE"
    echo "export DOCKER_HOST=unix:///run/user/\$(id -u)/docker.sock" >> "$RC_FILE"
    echo "Updated $RC_FILE with Docker environment variables."
  fi
done

echo "Step 8: Creating drive-letter symlinks for Docker Compose path conversion..."
# Docker Compose converts W:\ to /w/ but WSL mounts drives at /mnt/w/
for DRIVE_LETTER in {a..z}; do
  if [ -d "/mnt/$DRIVE_LETTER" ] && [ ! -e "/$DRIVE_LETTER" ]; then
    sudo ln -s "/mnt/$DRIVE_LETTER" "/$DRIVE_LETTER" 2>/dev/null && \
      echo "Created symlink /$DRIVE_LETTER -> /mnt/$DRIVE_LETTER"
  fi
done

echo "Step 9: Deploying WSL2-side uninstall script..."
ASSETS_DIR="$(dirname "$(realpath "$0")")/../assets"
mkdir -p ~/.docker
# Strip CR on the way in rather than plain `cp`. The asset is read from the Windows
# filesystem, where a checkout whose line endings drifted to CRLF — despite the repo's
# `.gitattributes` pinning LF, since only the *worktree* drifts and `git status` stays
# clean — yields a script bash cannot run: the shebang becomes `…/env bash\r`, and every
# block reports `syntax error near unexpected token $'do\r'`. That breaks nothing until
# someone actually uninstalls, which is exactly when a broken uninstaller is worst.
# `tr -d '\r'` is a no-op on a correct LF asset, so this costs nothing to keep.
tr -d '\r' < "$ASSETS_DIR/uninstall-docker-wsl2-engine.sh" > ~/.docker/uninstall-docker-wsl2-engine.sh
chmod +x ~/.docker/uninstall-docker-wsl2-engine.sh

echo ""
echo "=== WSL2 Setup Complete ==="
echo "Next: run install-docker-wsl2-windows-integration.ps1 from Windows to finish the Windows-side integration."
echo ""

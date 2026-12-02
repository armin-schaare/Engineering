#!/usr/bin/env bash
# uninstall-docker-wsl2-engine.sh
# Synopsis:  Removes rootless Docker engine, plugins, and shell integration from WSL2.
# Usage:     Invoked by uninstall-docker-wsl2.ps1 — do not run directly.
# Requires:  The WSL2 distro where install-docker-wsl2-engine.sh was run, sudo privileges.
# Part of the docker-wsl2-setup skill.
set -e

echo "Stopping Docker user service..."
systemctl --user stop docker || true
systemctl --user disable docker || true

echo "Removing systemd override and service files..."
rm -rf ~/.config/systemd/user/docker.service.d
rm -f ~/.config/systemd/user/docker.service
systemctl --user daemon-reload

echo "Removing Docker Compose and Buildx plugins..."
rm -f ~/.docker/cli-plugins/docker-compose
rm -f ~/.docker/cli-plugins/docker-buildx

echo "Removing Docker data and configuration..."
rm -rf ~/.docker
rm -rf ~/.local/share/docker

echo "Removing rootless Docker binaries..."
rm -f ~/bin/dockerd \
       ~/bin/dockerd-rootless.sh \
       ~/bin/dockerd-rootless-setuptool.sh \
       ~/bin/docker \
       ~/bin/docker-proxy \
       ~/bin/docker-init \
       ~/bin/containerd \
       ~/bin/containerd-shim-runc-v2 \
       ~/bin/ctr \
       ~/bin/rootlesskit \
       ~/bin/runc \
       ~/bin/vpnkit

echo "Removing Docker environment from shell configuration..."
for RC_FILE in ~/.bashrc ~/.zshrc; do
  if [ -f "$RC_FILE" ]; then
    sed -i '/# Docker rootless configuration/d' "$RC_FILE"
    sed -i '/export PATH.*HOME\/bin.*PATH/d' "$RC_FILE"
    sed -i '/export DOCKER_HOST=unix.*docker.sock/d' "$RC_FILE"
    sed -i '/^$/N;/^\n$/d' "$RC_FILE"
    echo "Cleaned up $RC_FILE"
  fi
done

echo "Disabling lingering..."
sudo loginctl disable-linger "$USER"

echo ""
echo "WSL2-side uninstall complete."

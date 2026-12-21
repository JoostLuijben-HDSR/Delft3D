#!/usr/bin/env bash
# Make room on a GitHub-hosted runner for the large Intel oneAPI images.
set -uo pipefail

echo "Disk space before:"
df -h / /mnt 2>/dev/null || df -h /

sudo rm -rf /usr/share/dotnet /usr/local/lib/android /opt/ghc /usr/local/.ghcup \
    /opt/hostedtoolcache/CodeQL /usr/local/share/boost /usr/share/swift /usr/local/julia* || true
sudo docker image prune --all --force > /dev/null || true

# Put Docker's data on the larger temporary disk when there is one.
if mountpoint -q /mnt; then
    avail_gb=$(df --output=avail -BG /mnt | tail -1 | tr -dc '0-9')
    if [ "${avail_gb:-0}" -gt 40 ]; then
        echo "Moving Docker data root to /mnt/docker (${avail_gb} GB free)"
        sudo systemctl stop docker docker.socket || true
        sudo mkdir -p /mnt/docker /etc/docker
        if [ -s /etc/docker/daemon.json ]; then
            sudo jq '. + {"data-root": "/mnt/docker"}' /etc/docker/daemon.json | sudo tee /etc/docker/daemon.json.new > /dev/null
            sudo mv /etc/docker/daemon.json.new /etc/docker/daemon.json
        else
            echo '{"data-root": "/mnt/docker"}' | sudo tee /etc/docker/daemon.json > /dev/null
        fi
        sudo systemctl start docker
    fi
fi

echo "Disk space after:"
df -h / /mnt 2>/dev/null || df -h /
docker info --format 'Docker root: {{.DockerRootDir}}'

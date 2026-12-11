#!/usr/bin/env bash
# Runs INSIDE the golden Tart VM (as the image's `admin` user) when runners.sh
# builds it, fed on stdin after a line that sets RUNNER_VERSION and
# RUNNER_SHA256. Prepares everything a job VM needs, but registers nothing:
# each job VM is a throwaway clone of this one and gets a one-shot (JIT) runner.
set -euo pipefail

: "${RUNNER_VERSION:?}" "${RUNNER_SHA256:?}"

# The host drives VMs through `tart exec` (guest agent), so the image's SSH
# server with its default admin/admin login isn't needed: turn it off.
# `systemsetup -setremotelogin off` would need Full Disk Access; `launchctl
# disable` doesn't, and persists into every clone.
sudo -n launchctl disable system/com.openssh.sshd
sudo -n launchctl bootout system/com.openssh.sshd 2>/dev/null || true

export PATH="/opt/homebrew/bin:$PATH"
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1
command -v xcodegen >/dev/null || brew install -q xcodegen

# Replace whatever runner the image ships with the verified release.
dir="$HOME/actions-runner"
rm -rf "$dir"
mkdir -p "$dir"
cd "$dir"
tarball="actions-runner-osx-arm64-${RUNNER_VERSION}.tar.gz"
curl -fsSL -o "$tarball" \
  "https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/${tarball}"
echo "${RUNNER_SHA256}  ${tarball}" | shasum -a 256 -c -
tar xzf "$tarball"
rm -f "$tarball"

echo "golden ready: runner ${RUNNER_VERSION}, $(xcodebuild -version | head -1), xcodegen $(xcodegen --version | awk '{print $2}')"

#!/usr/bin/env bash
# Runs INSIDE a Tart macOS VM (as the image's auto-logged-in `admin` user), fed
# on stdin by runners.sh after it prepends:
#   RUNNER_TOKEN=…  RUNNER_NAME=…  RUNNER_VERSION=…  RUNNER_SHA256=…  ORG_URL=…  RUNNER_GROUP=…
# Installs the GitHub Actions runner as a per-user LaunchAgent (svc.sh), which
# needs the GUI login session the image auto-logs in to: simulators require it.
set -euo pipefail

: "${RUNNER_TOKEN:?}" "${RUNNER_NAME:?}" "${RUNNER_VERSION:?}" "${RUNNER_SHA256:?}" "${ORG_URL:?}" "${RUNNER_GROUP:?}"

# The host drives the VM through `tart exec` (guest agent), so the image's SSH
# server with its default admin/admin login isn't needed: turn it off. The
# image's admin has passwordless sudo. `systemsetup -setremotelogin off` would
# need Full Disk Access; `launchctl disable` doesn't and persists across reboots.
sudo -n launchctl disable system/com.openssh.sshd
sudo -n launchctl bootout system/com.openssh.sshd 2>/dev/null || true

export PATH="/opt/homebrew/bin:$PATH"
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1

command -v xcodegen >/dev/null || brew install -q xcodegen

dir="$HOME/actions-runner"
if [[ -f "$dir/.runner" ]]; then
  echo "runner already configured in $dir; leaving it"
  exit 0
fi

mkdir -p "$dir"
cd "$dir"
tarball="actions-runner-osx-arm64-${RUNNER_VERSION}.tar.gz"
curl -fsSL -o "$tarball" \
  "https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/${tarball}"
echo "${RUNNER_SHA256}  ${tarball}" | shasum -a 256 -c -
tar xzf "$tarball"
rm -f "$tarball"

# Default labels (self-hosted, macOS, ARM64) are added by the runner itself.
./config.sh --unattended --replace \
  --url "$ORG_URL" --token "$RUNNER_TOKEN" \
  --name "$RUNNER_NAME" --runnergroup "$RUNNER_GROUP" \
  --labels macmini,tart --work _work

./svc.sh install
./svc.sh start
echo "runner $RUNNER_NAME installed and started"

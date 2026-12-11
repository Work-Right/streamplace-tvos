# Self-hosted macOS runners

Two GitHub Actions runners for the `Work-Right` org, each in its own
[Tart](https://github.com/openai/tart) macOS VM on the Mac mini. They're the
macOS counterpart of the OrbStack `runner` VM that hosts the Linux runners.

```
infra/gha-macos-runners/runners.sh up [1|2]   # create, start and register (default 2)
infra/gha-macos-runners/runners.sh status     # VMs, LaunchAgents, GitHub's view
infra/gha-macos-runners/runners.sh down       # deregister, stop and delete
```

Prerequisites: `brew install openai/tools/tart`. Homebrew makes you trust that tap
first: `brew trust --formula openai/tools/tart` and `brew trust --formula openai/tools/softnet`.
You also need `gh` with the `admin:org` scope.

## How it works

- **Image:** `ghcr.io/cirruslabs/macos-tahoe-xcode:27.2`, which matches local
  Xcode. Override it with `GHA_MACOS_IMAGE`. The first clone pulls tens of GB.
- **VMs:** `gha-macos-1` and `gha-macos-2`. Each gets 4 vCPUs and 12 GB of RAM
  (`GHA_MACOS_CPUS`, `GHA_MACOS_MEMORY_MB`). macOS's license allows at most two
  macOS VMs per host.
- **Keep-alive:** each VM has its own LaunchAgent,
  `~/Library/LaunchAgents/com.workright.tart-runner.gha-macos-N.plist`. It
  runs `tart run --no-graphics` with `KeepAlive`, so the VMs come back after a
  crash or a reboot (the host auto-logs in, as it already does for the
  OrbStack runner). Logs go to `~/Library/Logs/com.workright.tart-runner.*.log`.
- **Provisioning:** `provision-vm.sh` is piped in through `tart exec`, so there's
  no SSH. It installs xcodegen and the latest `actions/runner`, after checking
  the tarball's SHA-256 against the one in the release notes. It then registers
  the runner with the org and installs it as the VM user's LaunchAgent, which
  runs in the auto-login GUI session that simulators need. Running `up` again is
  safe: it skips VMs that already exist and runners that are already set up.
- **Registration:** org-level runners in a dedicated `macos-tart` runner
  group. `up` creates the group if it's missing and opens it only to the
  repos in `GHA_MACOS_REPOS` (space-separated; default `streamplace-tvos`),
  never to public repos. Each runner is named `macmini-gha-macos-N` and has
  the labels `self-hosted, macOS, ARM64, macmini, tart`. A workflow selects
  them with `runs-on: [self-hosted, macOS, ARM64, macmini]`. To let another
  repo use them, rerun `up` with that repo added to `GHA_MACOS_REPOS`.

## Trade-offs

- **Isolation:** jobs run inside a VM, not as the host user, so they can't
  read the host's home directory, keychains, 1Password token or `gh`
  credentials. Provisioning turns off the guest's SSH server (Remote Login);
  the host drives the VM through `tart exec`. The image's default
  `admin`/`admin` account stays, because auto-login depends on it, but with
  SSH off it has no network login. The two VMs share Tart's NAT network.
  Softnet would isolate them from each other, but it needs a setuid helper
  on the host, so it isn't used.
- **Persistent, not ephemeral:** like the Linux runner, each VM keeps its state
  between jobs. Builds stay warm (DerivedData, SwiftPM), but one job can affect
  the next. Only same-repo branches of the repos in the runner group can run
  here: the group excludes public repos, and forks of a private repo can't
  trigger workflows. If that ever changes, switch to ephemeral clones of a
  golden VM for each job.
- **No hosted fallback:** if both VMs are down, private-repo jobs queue until
  one is back. Check with `runners.sh status`.
- **Image updates:** to move to a new Xcode, run `runners.sh down`, then `up`
  with `GHA_MACOS_IMAGE` set to the new tag.

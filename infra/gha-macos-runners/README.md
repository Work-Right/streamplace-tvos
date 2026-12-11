# Self-hosted macOS runners (on demand)

GitHub Actions runners for the `Work-Right` org, run in
[Tart](https://github.com/openai/tart) macOS VMs on the Mac mini. A VM exists
only while a job needs it, so an idle machine pays no memory for CI. Jobs run
in a VM, never as the host user, which is the same idea as the OrbStack `runner`
VM that hosts the Linux runners.

```
infra/gha-macos-runners/runners.sh up              # build golden VM if needed, start the dispatcher
infra/gha-macos-runners/runners.sh status          # dispatcher, VMs, GitHub's view, recent log
infra/gha-macos-runners/runners.sh golden          # rebuild the golden VM
infra/gha-macos-runners/runners.sh down [--purge]  # stop it all (--purge: delete golden too)
```

Prerequisites:

- Tart: `brew install openai/tools/tart`. Homebrew first needs
  `brew trust --formula openai/tools/tart` and
  `brew trust --formula openai/tools/softnet`.
- `gh`, logged in with the `admin:org` scope.
- `jq`.

## How it works

- **Golden VM:** `gha-macos-golden` is cloned from
  `ghcr.io/cirruslabs/macos-tahoe-xcode:27.2`. You can override the image with
  `GHA_MACOS_IMAGE`. The first pull is about 71 GB compressed.
  `provision-golden.sh` sets it up once. It disables sshd, installs xcodegen,
  and unpacks the latest `actions/runner` after checking its SHA-256 against the
  release notes. Then the VM shuts itself down and stays stopped. It never
  registers a runner.
- **Dispatcher:** a LaunchAgent, `com.workright.gha-macos-dispatcher`, runs
  `runners.sh dispatch`. It uses an installed copy in
  `~/Library/Application Support/gha-macos-runners/bin`, not the copy in this
  checkout. Every 20 seconds it asks GitHub for queued jobs in the allowed
  repos that want `[self-hosted, macOS, ARM64, macmini]` and haven't been
  assigned a runner yet.
- **Job VMs:** for each queued job, the dispatcher makes an APFS
  copy-on-write clone of the golden VM. The clone takes about 1 s and almost no
  disk. The clone gets a fresh MAC address and is booted. It then gets a
  one-shot JIT runner, whose config goes in on stdin through `tart exec`. When
  the job ends, the runner exits, and the VM and its registration are deleted.
- **Limits:** at most two VMs run at once, because macOS allows only two macOS
  VMs per host. Each has 6 vCPUs and 12 GB, set with `GHA_MACOS_CPUS` and
  `GHA_MACOS_MEMORY_MB`.
- **Safety nets:**
  - A VM whose runner gets no job within 5 minutes is discarded. This
    happens when another VM took the job.
  - Every VM is killed after 2 hours.
  - After each launch, the dispatcher waits 30 seconds before launching
    again, because GitHub can be slow to report that a job was picked up.
  - When the dispatcher starts or stops, it discards any leftover job VMs.
- **Runner updates:** once a day, when no job is running, the dispatcher checks
  for a new `actions/runner` release and rebuilds the golden VM if there is
  one. GitHub stops accepting runners that are too far out of date.
- **Access:** runners join a dedicated `macos-tart` runner group. Only the
  repos in `GHA_MACOS_REPOS` can use it (space-separated; default
  `streamplace-tvos`), and public repos never can. To add a repo, rerun `up`
  with that repo added to `GHA_MACOS_REPOS`.
- **Logs:** `~/Library/Logs/gha-macos-dispatcher.log`.

Measured on PR #2's Build:

- The dispatcher saw the queued job within one poll.
- The job started 21 s after launch (clone, boot, runner registration).
- The job took 59 s.
- About 5 s after the job ended, nothing was left running.

## Trade-offs

- **Memory:** nothing while idle. Up to 12 GB per running job.
- **Latency:** about 20 s of polling plus about 20 s of boot before a job starts.
- **No warm cache:** every job starts from the golden VM, so nothing carries
  over between runs (DerivedData, SwiftPM). That's fine at this project's size.
  It's also the safer default: one job can't tamper with the next.
- **Isolation:** jobs can't read the host's home directory, keychains,
  1Password token or `gh` credentials. Guests keep the image's `admin`/`admin`
  account, because auto-login depends on it, but with SSH off there's no network
  login. Running VMs share Tart's NAT network. Softnet would separate them, but
  it needs a setuid helper on the host.
- **Down means queued:** if the dispatcher is down, jobs queue. They don't fall
  back to hosted runners. `runners.sh status` shows the state, and launchd
  restarts a crashed dispatcher.
- **Moving to a new Xcode:** set `GHA_MACOS_IMAGE` to the new tag and run
  `runners.sh golden`.

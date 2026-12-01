# ci-ami

Builds the AMI magus2's heavy CI jobs run on (magus2 `.github/workflows/ci.yml`: the C++ build legs, ASan, the
Rust suites): Ubuntu 24.04 with gcc-13, cmake, ninja, mold, sccache, the Rust toolchain and the GitHub Actions
runner baked in. An instance of it runs one job and terminates. It installs nothing at boot and carries only a
single-bucket S3 build-cache IAM profile (`sorcery-magus2-ci-cache`, no `DeleteObject`).

```sh
make init       # packer plugins
make validate
make bump       # update RUNNER_VERSION + RUNNER_SHA256 in scripts/provision.sh
make build      # refuses a dirty tree; names the image ci-runner-x86_64-<timestamp>-<sha>
make prune      # deregister old AMIs + snapshots (KEEP=2 default, DRY_RUN=1 to preview)
```

Builds in ap-northeast-1 with the `sorcery-main` profile. Nothing else has to change after a build: magus2's
`scripts/ci/cloud_runner.py` starts the newest available image tagged `image_family=ci-runner-x86_64`, and iac's
launch role (`tf/environments/main-apne1/base/ci-runners.tf`) allows no image without that tag. To roll back,
deregister the bad image; the one before it is the newest again. `/etc/ci-ami.json` on the image records its
version, source AMI and what it baked, and the AMI itself carries the `actions_runner` tag.

## What an instance does

1. `ci-runner.service` runs `ci-runner-boot` as root. It reads the instance's user data, which is one line: the
   just-in-time runner config GitHub issued for this instance. Anything that is not base64 stops the boot, and cloud-init is told to ignore user data, so nothing in it is ever executed.
2. It starts the runner as `runner` with a clean environment. IMDSv2 (`hop_limit = 1`) stays reachable by
   `runner` so `sccache` can fetch temporary credentials for the single-bucket S3 cache role. The runner takes
   exactly one job; GitHub removes its registration afterwards.
3. When the runner exits, for any reason, the unit powers the instance off. The launch template makes power-off
   a termination.
4. `ci-runner-deadline.timer` powers it off 150 minutes after boot regardless.

The job's user has no sudo except `sysctl -w vm.mmap_rnd_bits=28` (already the boot value; the ASan job runs that
command). So a job cannot stop the deadline timer or start sshd. sshd is disabled and Packer's key is removed;
the security group has no inbound rule either.

Two kernel settings are baked because magus2's tests need them (`files/60-ci-runner.conf`): the ASan mmap
entropy, and unprivileged user namespaces for the per-test sandbox.

## Upkeep

- GitHub stops assigning jobs to a runner 63 days after a newer runner release (`start-gate-runners` warns once
  14 days or fewer remain). Upkeep flow:
  ```sh
  make bump
  git diff scripts/provision.sh && git commit -am "bump actions/runner"
  make build
  make prune DRY_RUN=1 && make prune
  ```
  The rebuild also picks up Ubuntu's security updates and the current stable Rust.
- A package a job turns out to need goes in `scripts/provision.sh`, not in the workflow: a runner has no sudo.
- `make prune` protects the newest `KEEP` (`>= 2`, default `2`) available AMIs and skips any AMI referenced by an
  active or stopped EC2 instance before deregistering the AMI and deleting its EBS snapshot(s).

`provision.sh` ends with a smoke test as the job's user (`sccache` C++23 LTO + `-MF` depfile + GNU `ld` +
`SCCACHE_RECACHE=1`, `mold` link, Rust `--lib` cache hit + `cargo clippy`, clean daemon stop, test sandbox probe,
sudo rule and absence of general sudo). A build that fails it makes no image.

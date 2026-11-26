# ci-ami

Builds the AMI magus2's heavy CI jobs run on (magus2 `.github/workflows/ci.yml`: the C++ build legs, ASan, the
Rust suites): Ubuntu 24.04 with gcc-13, cmake, ninja, mold, the Rust toolchain and the GitHub Actions runner baked
in. An instance of it runs one job and terminates. It installs nothing at boot, has no build cache and no IAM role.

```sh
make init       # packer plugins
make validate
make build      # refuses a dirty tree; names the image ci-runner-x86_64-<date>-<sha>
```

Builds in ap-northeast-1 with the `sorcery-main` profile. Nothing else has to change after a build: magus2's
`scripts/ci/cloud_runner.py` starts the newest available image tagged `image_family=ci-runner-x86_64`, and iac's
launch role (`tf/environments/main-apne1/base/ci-runners.tf`) allows no image without that tag. To roll back,
deregister the bad image; the one before it is the newest again. `/etc/ci-ami.json` on the image records its
version, source AMI and what it baked.

## What an instance does

1. `ci-runner.service` runs `ci-runner-boot` as root. It reads the instance's user data, which is one line: the
   just-in-time runner config GitHub issued for this instance. Anything that is not base64 stops the boot, and cloud-init is told to ignore user data, so nothing in it is ever executed.
2. It blocks the metadata service for the job's user, then starts the runner as `runner` with a clean
   environment. The runner takes exactly one job; GitHub removes its registration afterwards.
3. When the runner exits, for any reason, the unit powers the instance off. The launch template makes power-off
   a termination.
4. `ci-runner-deadline.timer` powers it off 150 minutes after boot regardless.

The job's user has no sudo except `sysctl -w vm.mmap_rnd_bits=28` (already the boot value; the ASan job runs that
command). So a job cannot stop the deadline timer, reopen the metadata service or start sshd. sshd is disabled
and Packer's key is removed; the security group has no inbound rule either.

Two kernel settings are baked because magus2's tests need them (`files/60-ci-runner.conf`): the ASan mmap
entropy, and unprivileged user namespaces for the per-test sandbox.

## Upkeep

- GitHub stops assigning jobs to a runner 63 days after a newer runner release. Every other month at the
  latest: set `RUNNER_VERSION` and `RUNNER_SHA256` in `scripts/provision.sh` from
  <https://github.com/actions/runner/releases>, commit, `make build`. The rebuild also picks up Ubuntu's
  security updates and the current stable Rust.
- A package a job turns out to need goes in `scripts/provision.sh`, not in the workflow: a runner has no sudo.
- Old images cost only their snapshot (about 10 GB each). Deregister them when there are more than a few.

`provision.sh` ends with a smoke test as the job's user (an LTO C++23 build linked with mold, cargo, the test
sandbox's namespace probe, the sudo rule and the absence of any other). A build that fails it makes no image.

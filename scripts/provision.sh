#!/usr/bin/env bash
# Everything a magus2 CI job needs, baked: a runner installs nothing at boot, has no cache and no IAM role, and
# lives for one job. What is here is what magus2's .github/workflows/ci.yml used to install per job or took
# from the hosted image: the C++ toolchain, the Rust toolchain, the GitHub Actions runner, and two kernel
# settings its tests need.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

# https://github.com/actions/runner/releases - GitHub stops sending jobs to a runner 63 days after a newer
# release, so bump both lines and rebuild at least every other month (README, "Upkeep").
RUNNER_VERSION=2.338.2
RUNNER_SHA256=baebf204307bac6193480852732f0aba2ae97b6c5597c244f4d5558390147c40
RUST_TOOLCHAIN=stable # ci.yml uses dtolnay/rust-toolchain@stable; that step updates this at job time if stale

FILES=/tmp/ci-ami-files

apt-get update -q
apt-get install -y -q --no-install-recommends \
  build-essential gcc-13 g++-13 cmake ninja-build mold pkg-config \
  libzstd-dev zlib1g-dev libssl-dev libwayland-dev libxkbcommon-dev libasound2-dev libudev-dev libfontconfig1-dev \
  git curl ca-certificates jq zstd unzip xz-utils ripgrep python3 python3-yaml \
  iproute2 util-linux iptables sudo

# --- the job's user: no sudo beyond the one sysctl, no login ---------------------------------------------------
useradd --create-home --shell /bin/bash runner
install -m 0440 -o root -g root "$FILES/ci-runner.sudoers" /etc/sudoers.d/ci-runner
visudo -cf /etc/sudoers.d/ci-runner

# --- Rust, as the job's user ----------------------------------------------------------------------------------
curl -fsSL https://static.rust-lang.org/rustup/dist/x86_64-unknown-linux-gnu/rustup-init -o /tmp/rustup-init
RUSTUP_INIT_SHA256=$(sha256sum /tmp/rustup-init | cut -d' ' -f1)
chmod 0755 /tmp/rustup-init
runuser -u runner -- /tmp/rustup-init -y --no-modify-path --profile minimal \
  --default-toolchain "$RUST_TOOLCHAIN" --component rustfmt --component clippy
rm -f /tmp/rustup-init

# --- the GitHub Actions runner --------------------------------------------------------------------------------
curl -fsSL "https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/actions-runner-linux-x64-${RUNNER_VERSION}.tar.gz" \
  -o /tmp/actions-runner.tar.gz
echo "${RUNNER_SHA256}  /tmp/actions-runner.tar.gz" | sha256sum -c -
install -d -o runner -g runner /opt/actions-runner
runuser -u runner -- tar -xzf /tmp/actions-runner.tar.gz -C /opt/actions-runner
rm -f /tmp/actions-runner.tar.gz
/opt/actions-runner/bin/installdependencies.sh

# --- boot: one job, then off ----------------------------------------------------------------------------------
install -m 0755 -o root -g root "$FILES/ci-runner-boot" /usr/local/sbin/ci-runner-boot
install -m 0644 -o root -g root "$FILES/ci-runner.service" "$FILES/ci-runner-deadline.service" \
  "$FILES/ci-runner-deadline.timer" /etc/systemd/system/
install -m 0644 -o root -g root "$FILES/60-ci-runner.conf" /etc/sysctl.d/60-ci-runner.conf
systemctl daemon-reload
# Enabled, not started: they act on the next boot, which is a runner's, not this build instance's.
systemctl enable ci-runner.service ci-runner-deadline.timer
sysctl --system >/dev/null

# --- nothing listens, nothing changes under a job ---------------------------------------------------------------
# No sshd on later boots (Packer's own session is already open, and it removes its key afterwards).
systemctl disable ssh.service ssh.socket 2>/dev/null || true
systemctl disable --now unattended-upgrades.service apt-daily.timer apt-daily-upgrade.timer 2>/dev/null || true
apt-get purge -y -q unattended-upgrades snapd
apt-get autoremove -y -q
apt-get clean
rm -rf "$FILES"

# --- prove the image can do the job before it is an image -------------------------------------------------------
as_runner() { runuser -u runner -- env HOME=/home/runner PATH=/home/runner/.cargo/bin:/usr/sbin:/usr/bin:/sbin:/bin "$@"; }
SMOKE=$(as_runner mktemp -d)
cat > "$SMOKE/main.cpp" <<'EOF'
#include <format>
#include <iostream>
int main() { std::cout << std::format("{}\n", 42); }
EOF
as_runner g++-13 -std=c++23 -O2 -flto=auto -fuse-ld=mold -o "$SMOKE/main" "$SMOKE/main.cpp"
test "$(as_runner "$SMOKE/main")" = 42
as_runner cargo --version
as_runner cargo fmt --version
as_runner cargo clippy --version
as_runner cmake --version | head -1
as_runner ninja --version
# The test sandbox's own probe (magus2 test/support/shm_sandbox.sh), as the job's user.
as_runner unshare --user --map-root-user --mount --net --propagation private -- \
  sh -c 'mount -t tmpfs -o size=1m tmpfs /dev/shm && ip link set lo up'
test "$(cat /proc/sys/vm/mmap_rnd_bits)" = 28
as_runner sudo -n /usr/sbin/sysctl -w vm.mmap_rnd_bits=28 >/dev/null
if as_runner sudo -n true 2>/dev/null; then echo "runner has general sudo" >&2; exit 1; fi
as_runner /opt/actions-runner/config.sh --version
rm -rf "$SMOKE"

cat > /etc/ci-ami.json <<EOF
{
  "name": "${CI_AMI_NAME}",
  "version": "${CI_AMI_VERSION}",
  "git_sha": "${CI_AMI_GIT_SHA}",
  "source_ami": "${CI_AMI_SOURCE}",
  "source_ami_name": "${CI_AMI_SOURCE_NAME}",
  "actions_runner": "${RUNNER_VERSION}",
  "actions_runner_sha256": "${RUNNER_SHA256}",
  "rustup_init_sha256": "${RUSTUP_INIT_SHA256}",
  "rustc": "$(as_runner rustc --version)",
  "gcc": "$(dpkg-query -W -f='${Version}' gcc-13)",
  "cmake": "$(dpkg-query -W -f='${Version}' cmake)",
  "ninja": "$(dpkg-query -W -f='${Version}' ninja-build)",
  "mold": "$(dpkg-query -W -f='${Version}' mold)",
  "libc6": "$(dpkg-query -W -f='${Version}' libc6)"
}
EOF
cat /etc/ci-ami.json

#!/usr/bin/env bash
# Everything a magus2 CI job needs, baked: a runner installs nothing at boot, uses sccache against the
# single-bucket regional S3 cache role, and lives for one job. What is here is what magus2's
# .github/workflows/ci.yml needs: the C++ toolchain, Rust toolchain, sccache, GitHub Actions runner, and two
# kernel settings its tests need.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

# https://github.com/actions/runner/releases - GitHub stops sending jobs to a runner 63 days after a newer
# release, so run `make bump`, commit, and `make build && make prune` before expiry (README, "Upkeep").
RUNNER_VERSION=2.338.2
RUNNER_SHA256=baebf204307bac6193480852732f0aba2ae97b6c5597c244f4d5558390147c40
SCCACHE_VERSION=0.20.1
SCCACHE_SHA256=c9f6c5a3ae84d9da0956b28c357a365827bda33f3383647fc0b67484c74a5ea9
GCC16_VERSION=16.2.0
GCC16_SHA512=c51c30ca7422d0cbecf504b2e0f33c3aca31e0f90a76b65217f465163fa6fa17b3f5de39e145c47e5bab90ac0ce7fff3b03c8d553ae36e01faaea5a50f8648d1
GMP_VERSION=6.3.0
GMP_SHA256=ac28211a7cfb609bae2e2c8d6058d66c8fe96434f740cf6fe2e47b000d1c20cb
MPFR_VERSION=4.2.2
MPFR_SHA256=9ad62c7dc910303cd384ff8f1f4767a655124980bb6d8650fe62c815a231bb7b
MPC_VERSION=1.3.1
MPC_SHA256=ab642492f5cf882b74aa0cb730cd410a81edcdbec895183ce930e706c1c759b8
ISL_VERSION=0.24
ISL_SHA256=fcf78dd9656c10eb8cf9fbd5f59a0b6b01386205fe1934b3b287a0a1898145c0
RUST_TOOLCHAIN=stable # ci.yml uses dtolnay/rust-toolchain@stable; that step updates this at job time if stale

FILES=/tmp/ci-ami-files
APT=(apt-get -y -q -o DPkg::Lock::Timeout=300)
# Packer starts this as root in /home/ubuntu with root's HOME; the job's user can use neither.
cd /
as_runner() { runuser -u runner -- env HOME=/home/runner PATH=/home/runner/.cargo/bin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin "$@"; }

# First boot is still running its own package work; let it finish, and wait for the lock after that.
cloud-init status --wait >/dev/null || true
"${APT[@]}" update
"${APT[@]}" install --no-install-recommends \
  build-essential gcc-13 g++-13 flex bison cmake ninja-build mold pkg-config \
  libzstd-dev zlib1g-dev libssl-dev libwayland-dev libxkbcommon-dev libasound2-dev libudev-dev libfontconfig1-dev \
  git curl ca-certificates jq zstd unzip xz-utils bzip2 ripgrep python3 python3-yaml \
  iproute2 util-linux sudo

# --- the job's user: no sudo beyond the one sysctl, no login ---------------------------------------------------
useradd --create-home --shell /bin/bash runner
install -m 0440 -o root -g root "$FILES/ci-runner.sudoers" /etc/sudoers.d/ci-runner
visudo -cf /etc/sudoers.d/ci-runner

# --- Rust, as the job's user ----------------------------------------------------------------------------------
curl -fsSL https://static.rust-lang.org/rustup/dist/x86_64-unknown-linux-gnu/rustup-init -o /tmp/rustup-init
RUSTUP_INIT_SHA256=$(sha256sum /tmp/rustup-init | cut -d' ' -f1)
chmod 0755 /tmp/rustup-init
as_runner /tmp/rustup-init -y --no-modify-path --profile minimal \
  --default-toolchain "$RUST_TOOLCHAIN" --component rustfmt --component clippy
rm -f /tmp/rustup-init

# --- GCC 16 (/opt/gcc-16, symlinked to /usr/local/bin/{gcc-16,g++-16}) ----------------------------------------
# Build in tmpfs so the 4-stage PGO+LTO bootstrap never bloats the 24 GB root EBS volume.
mkdir -p /tmp/gcc16-src
mount -t tmpfs -o size=40G tmpfs /tmp/gcc16-src
trap 'if mountpoint -q /tmp/gcc16-src; then umount /tmp/gcc16-src && rmdir /tmp/gcc16-src; fi' EXIT
curl -4 -fsSL "https://gcc.gnu.org/pub/gcc/releases/gcc-${GCC16_VERSION}/gcc-${GCC16_VERSION}.tar.xz" -o "/tmp/gcc16-src/gcc-${GCC16_VERSION}.tar.xz"
curl -4 -fsSL "https://gcc.gnu.org/pub/gcc/infrastructure/gmp-${GMP_VERSION}.tar.bz2" -o "/tmp/gcc16-src/gmp-${GMP_VERSION}.tar.bz2"
curl -4 -fsSL "https://gcc.gnu.org/pub/gcc/infrastructure/mpfr-${MPFR_VERSION}.tar.bz2" -o "/tmp/gcc16-src/mpfr-${MPFR_VERSION}.tar.bz2"
curl -4 -fsSL "https://gcc.gnu.org/pub/gcc/infrastructure/mpc-${MPC_VERSION}.tar.gz" -o "/tmp/gcc16-src/mpc-${MPC_VERSION}.tar.gz"
curl -4 -fsSL "https://gcc.gnu.org/pub/gcc/infrastructure/isl-${ISL_VERSION}.tar.bz2" -o "/tmp/gcc16-src/isl-${ISL_VERSION}.tar.bz2"
echo "${GCC16_SHA512}  /tmp/gcc16-src/gcc-${GCC16_VERSION}.tar.xz" | sha512sum -c -
sha256sum -c - <<EOF
${GMP_SHA256}  /tmp/gcc16-src/gmp-${GMP_VERSION}.tar.bz2
${MPFR_SHA256}  /tmp/gcc16-src/mpfr-${MPFR_VERSION}.tar.bz2
${MPC_SHA256}  /tmp/gcc16-src/mpc-${MPC_VERSION}.tar.gz
${ISL_SHA256}  /tmp/gcc16-src/isl-${ISL_VERSION}.tar.bz2
EOF
tar -xf "/tmp/gcc16-src/gcc-${GCC16_VERSION}.tar.xz" -C /tmp/gcc16-src
tar -xf "/tmp/gcc16-src/gmp-${GMP_VERSION}.tar.bz2" -C "/tmp/gcc16-src/gcc-${GCC16_VERSION}"
tar -xf "/tmp/gcc16-src/mpfr-${MPFR_VERSION}.tar.bz2" -C "/tmp/gcc16-src/gcc-${GCC16_VERSION}"
tar -xf "/tmp/gcc16-src/mpc-${MPC_VERSION}.tar.gz" -C "/tmp/gcc16-src/gcc-${GCC16_VERSION}"
tar -xf "/tmp/gcc16-src/isl-${ISL_VERSION}.tar.bz2" -C "/tmp/gcc16-src/gcc-${GCC16_VERSION}"
ln -sfn "gmp-${GMP_VERSION}" "/tmp/gcc16-src/gcc-${GCC16_VERSION}/gmp"
ln -sfn "mpfr-${MPFR_VERSION}" "/tmp/gcc16-src/gcc-${GCC16_VERSION}/mpfr"
ln -sfn "mpc-${MPC_VERSION}" "/tmp/gcc16-src/gcc-${GCC16_VERSION}/mpc"
ln -sfn "isl-${ISL_VERSION}" "/tmp/gcc16-src/gcc-${GCC16_VERSION}/isl"
mkdir -p /tmp/gcc16-src/build /tmp/gcc16-src/tmp
(
  cd /tmp/gcc16-src/build
  export TMPDIR=/tmp/gcc16-src/tmp
  CC=gcc-13 CXX=g++-13 "/tmp/gcc16-src/gcc-${GCC16_VERSION}/configure" \
    --prefix=/opt/gcc-16 \
    --enable-languages=c,c++ \
    --disable-multilib \
    --enable-checking=release \
    --disable-nls \
    --with-build-config=bootstrap-lto
  make -j "$(nproc)" BOOT_CFLAGS="-O2 -march=x86-64-v3" profiledbootstrap
  make -j "$(nproc)" install-strip
)
ln -sfn /opt/gcc-16/bin/gcc /usr/local/bin/gcc-16
ln -sfn /opt/gcc-16/bin/g++ /usr/local/bin/g++-16
umount /tmp/gcc16-src
rm -rf /tmp/gcc16-src
trap - EXIT

# --- sccache --------------------------------------------------------------------------------------------------
curl -fsSL "https://github.com/mozilla/sccache/releases/download/v${SCCACHE_VERSION}/sccache-v${SCCACHE_VERSION}-x86_64-unknown-linux-musl.tar.gz" \
  -o /tmp/sccache.tar.gz
echo "${SCCACHE_SHA256}  /tmp/sccache.tar.gz" | sha256sum -c -
mkdir -p /tmp/sccache-unpack
tar -xzf /tmp/sccache.tar.gz --strip-components=1 -C /tmp/sccache-unpack \
  "sccache-v${SCCACHE_VERSION}-x86_64-unknown-linux-musl/sccache"
install -m 0755 -o root -g root /tmp/sccache-unpack/sccache /usr/local/bin/sccache
rm -rf /tmp/sccache.tar.gz /tmp/sccache-unpack

# --- the GitHub Actions runner --------------------------------------------------------------------------------
curl -fsSL "https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/actions-runner-linux-x64-${RUNNER_VERSION}.tar.gz" \
  -o /tmp/actions-runner.tar.gz
echo "${RUNNER_SHA256}  /tmp/actions-runner.tar.gz" | sha256sum -c -
install -d -o runner -g runner /opt/actions-runner
as_runner tar -xzf /tmp/actions-runner.tar.gz -C /opt/actions-runner
rm -f /tmp/actions-runner.tar.gz
/opt/actions-runner/bin/installdependencies.sh

# --- boot: one job, then off ----------------------------------------------------------------------------------
install -m 0755 -o root -g root "$FILES/ci-runner-boot" /usr/local/sbin/ci-runner-boot
install -m 0644 -o root -g root "$FILES/ci-runner.service" "$FILES/ci-runner-deadline.service" \
  "$FILES/ci-runner-deadline.timer" /etc/systemd/system/
install -m 0644 -o root -g root "$FILES/60-ci-runner.conf" /etc/sysctl.d/60-ci-runner.conf
# cloud-init would run user data that looks like a script or a cloud-config as root, before and regardless of
# ci-runner-boot's check. User data here is only ever read by ci-runner-boot. cloud-init itself stays: it
# grows the root filesystem to the launch template's volume size.
install -m 0644 -o root -g root "$FILES/99-ci-runner.cfg" /etc/cloud/cloud.cfg.d/99-ci-runner.cfg
systemctl daemon-reload
# Enabled, not started: they act on the next boot, which is a runner's, not this build instance's.
systemctl enable ci-runner.service ci-runner-deadline.timer
sysctl --system >/dev/null

# --- nothing listens, nothing changes under a job ---------------------------------------------------------------
# No sshd on later boots (Packer's own session is already open, and it removes its key afterwards).
systemctl disable ssh.service ssh.socket 2>/dev/null || true
systemctl disable --now unattended-upgrades.service apt-daily.timer apt-daily-upgrade.timer 2>/dev/null || true
"${APT[@]}" purge unattended-upgrades snapd
"${APT[@]}" autoremove
apt-get clean
rm -rf "$FILES"

# --- prove the image can do the job before it is an image -------------------------------------------------------
SMOKE=$(as_runner mktemp -d)
as_runner_sccache() { as_runner env SCCACHE_DIR="$SMOKE/sccache" "$@"; }
cat > "$SMOKE/main.cpp" <<'EOF'
#include <format>
#include <iostream>
int main() { std::cout << std::format("{}\n", 42); }
EOF
LTO_FLAGS=(
  -std=c++23 -O3 -march=x86-64-v3 -funroll-loops -mbmi2 -fno-plt
  "-ffile-prefix-map=$SMOKE/=" "-fmacro-prefix-map=$SMOKE/="
  -fdiagnostics-color -flto=auto -fno-fat-lto-objects
  -MD -MT main.o -MF "$SMOKE/main.d" -c
)
as_runner_sccache sccache g++-13 "${LTO_FLAGS[@]}" -o "$SMOKE/main.o" "$SMOKE/main.cpp"
rm -f "$SMOKE/main.o" "$SMOKE/main.d"
as_runner_sccache sccache g++-13 "${LTO_FLAGS[@]}" -o "$SMOKE/main.o" "$SMOKE/main.cpp"
test -s "$SMOKE/main.d"
as_runner_sccache sccache --show-stats --stats-format json | jq -e '
  .stats.requests_not_cacheable == 0 and
  .stats.non_cacheable_compilations == 0 and
  .stats.cache_hits.counts["C/C++"] == 1
' >/dev/null
as_runner g++-13 -flto=auto -o "$SMOKE/main" "$SMOKE/main.o"
test "$(as_runner "$SMOKE/main")" = 42
as_runner_sccache env SCCACHE_RECACHE=1 sccache g++-13 "${LTO_FLAGS[@]}" -o "$SMOKE/main.o" "$SMOKE/main.cpp"
as_runner_sccache sccache --show-stats --stats-format json | jq -e '
  .stats.cache_hits.counts["C/C++"] == 1 and
  .stats.forced_recaches >= 1
' >/dev/null
as_runner g++-13 -std=c++23 -O2 -fuse-ld=mold -o "$SMOKE/main_mold" "$SMOKE/main.cpp"
test "$(as_runner "$SMOKE/main_mold")" = 42

# GCC 16 smoke: sccache LTO hit, static libstdc++/libgcc (no libstdc++.so.6), and mold link.
as_runner_sccache sccache g++-16 "${LTO_FLAGS[@]}" -o "$SMOKE/main16.o" "$SMOKE/main.cpp"
rm -f "$SMOKE/main16.o" "$SMOKE/main.d"
as_runner_sccache sccache g++-16 "${LTO_FLAGS[@]}" -o "$SMOKE/main16.o" "$SMOKE/main.cpp"
test -s "$SMOKE/main.d"
as_runner_sccache sccache --show-stats --stats-format json | jq -e '
  .stats.requests_not_cacheable == 0 and
  .stats.non_cacheable_compilations == 0 and
  .stats.cache_hits.counts["C/C++"] == 2
' >/dev/null
as_runner g++-16 -flto=auto -static-libstdc++ -static-libgcc -o "$SMOKE/main16" "$SMOKE/main16.o"
test "$(as_runner "$SMOKE/main16")" = 42
if ldd "$SMOKE/main16" | grep -q 'libstdc++\.so'; then
  echo "main16 unexpectedly depends on libstdc++.so" >&2
  exit 1
fi
as_runner g++-16 -std=c++23 -O2 -fuse-ld=mold -static-libstdc++ -static-libgcc -o "$SMOKE/main16_mold" "$SMOKE/main.cpp"
test "$(as_runner "$SMOKE/main16_mold")" = 42

mkdir -p "$SMOKE/rust/src"
cat > "$SMOKE/rust/Cargo.toml" <<'EOF'
[package]
name = "smoke"
version = "0.1.0"
edition = "2021"
EOF
cat > "$SMOKE/rust/src/lib.rs" <<'EOF'
pub fn answer() -> u32 { 42 }
EOF
chown -R runner:runner "$SMOKE/rust"
as_runner_sccache env CARGO_INCREMENTAL=0 RUSTC_WRAPPER=sccache cargo build --lib --manifest-path "$SMOKE/rust/Cargo.toml"
as_runner cargo clean --manifest-path "$SMOKE/rust/Cargo.toml"
as_runner_sccache env CARGO_INCREMENTAL=0 RUSTC_WRAPPER=sccache cargo build --lib --manifest-path "$SMOKE/rust/Cargo.toml"
as_runner_sccache sccache --show-stats --stats-format json | jq -e '.stats.cache_hits.counts["Rust"] >= 1' >/dev/null
as_runner_sccache env CARGO_INCREMENTAL=0 RUSTC_WRAPPER=sccache cargo clippy --all-targets --manifest-path "$SMOKE/rust/Cargo.toml" -- -D warnings
as_runner_sccache sccache --stop-server
test ! -e /home/runner/.cache/sccache

as_runner cargo --version
as_runner cargo fmt --version
as_runner cargo clippy --version
as_runner sccache --version
as_runner cmake --version | head -1
as_runner ninja --version
# The test sandbox's own probe (magus2 test/support/shm_sandbox.sh), as the job's user.
as_runner unshare --user --map-root-user --mount --net --propagation private -- \
  sh -c 'mount -t tmpfs -o size=1m tmpfs /dev/shm && ip link set lo up'
test "$(cat /proc/sys/vm/mmap_rnd_bits)" = 28
as_runner sudo -n /usr/sbin/sysctl -w vm.mmap_rnd_bits=28 >/dev/null
if as_runner sudo -n true 2>/dev/null; then echo "runner has general sudo" >&2; exit 1; fi
as_runner /opt/actions-runner/config.sh --version
systemd-analyze verify /etc/systemd/system/ci-runner.service /etc/systemd/system/ci-runner-deadline.timer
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
  "sccache": "${SCCACHE_VERSION}",
  "sccache_sha256": "${SCCACHE_SHA256}",
  "rustup_init_sha256": "${RUSTUP_INIT_SHA256}",
  "rustc": "$(as_runner rustc --version)",
  "gcc": "$(dpkg-query -W -f='${Version}' gcc-13)",
  "gcc16": "$(/usr/local/bin/gcc-16 --version | head -1)",
  "gcc16_sha512": "${GCC16_SHA512}",
  "gcc16_build_config": "profiledbootstrap+bootstrap-lto+x86-64-v3",
  "cmake": "$(dpkg-query -W -f='${Version}' cmake)",
  "ninja": "$(dpkg-query -W -f='${Version}' ninja-build)",
  "mold": "$(dpkg-query -W -f='${Version}' mold)",
  "libc6": "$(dpkg-query -W -f='${Version}' libc6)"
}
EOF
cat /etc/ci-ami.json

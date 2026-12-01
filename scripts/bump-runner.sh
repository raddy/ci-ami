#!/usr/bin/env bash
# Update RUNNER_VERSION and RUNNER_SHA256 in scripts/provision.sh to the latest actions/runner release.
set -euo pipefail

PROVISION="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/provision.sh"

headers=(
  -H "Accept: application/vnd.github+json"
  -H "X-GitHub-Api-Version: 2022-11-28"
  -H "User-Agent: ci-ami-bump"
)
token="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
if [ -n "$token" ]; then
  headers+=(-H "Authorization: Bearer $token")
fi

release="$(curl -fsSL "${headers[@]}" https://api.github.com/repos/actions/runner/releases/latest)"
tag="$(jq -er '.tag_name' <<<"$release")"
version="${tag#v}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "bump-runner: unexpected tag_name: $tag" >&2; exit 1; }

asset="actions-runner-linux-x64-${version}.tar.gz"
sha="$(jq -r --arg a "$asset" '.assets[] | select(.name == $a) | .digest // empty' <<<"$release")"
sha="${sha#sha256:}"

if [ -z "$sha" ]; then
  body="$(jq -r '.body // ""' <<<"$release")"
  mapfile -t matches < <(grep -Eo "<!-- BEGIN SHA linux-x64 -->[0-9A-Fa-f]{64}<!-- END SHA linux-x64 -->" <<<"$body" || true)
  if [ "${#matches[@]}" -eq 1 ]; then
    sha="${matches[0]#<!-- BEGIN SHA linux-x64 -->}"
    sha="${sha%<!-- END SHA linux-x64 -->}"
  else
    mapfile -t matches < <(grep -Eo "[0-9A-Fa-f]{64}[[:space:]]+${asset//./\\.}" <<<"$body" || true)
    [ "${#matches[@]}" -eq 1 ] || { echo "bump-runner: could not uniquely match sha256 for $asset" >&2; exit 1; }
    sha="${matches[0]%%[[:space:]]*}"
  fi
fi

sha="$(tr 'A-F' 'a-f' <<<"$sha")"
[[ "$sha" =~ ^[0-9a-f]{64}$ ]] || { echo "bump-runner: invalid sha256 for $asset: $sha" >&2; exit 1; }

ver_count="$(grep -Ec '^RUNNER_VERSION=' "$PROVISION" || true)"
sha_count="$(grep -Ec '^RUNNER_SHA256=' "$PROVISION" || true)"
[ "$ver_count" -eq 1 ] && [ "$sha_count" -eq 1 ] || {
  echo "bump-runner: expected 1 RUNNER_VERSION= and 1 RUNNER_SHA256= line in $PROVISION" >&2
  exit 1
}

old_ver="$(grep -E '^RUNNER_VERSION=' "$PROVISION" | head -1)"
old_ver="${old_ver#RUNNER_VERSION=}"

tmp="$(mktemp "${PROVISION}.XXXXXX")"
trap 'rm -f "$tmp"' EXIT
awk -v v="$version" -v s="$sha" '
  /^RUNNER_VERSION=/ { print "RUNNER_VERSION=" v; next }
  /^RUNNER_SHA256=/  { print "RUNNER_SHA256=" s; next }
  { print }
' "$PROVISION" >"$tmp"
chmod --reference="$PROVISION" "$tmp"
mv "$tmp" "$PROVISION"
trap - EXIT

echo "bump-runner: ${old_ver} -> ${version} (${sha})"

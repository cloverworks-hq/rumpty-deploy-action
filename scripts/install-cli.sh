#!/usr/bin/env bash
# Downloads the pinned Rumpty CLI release for this runner, verifies its
# SHA-256 and writes the binary path to $GITHUB_OUTPUT as "bin".
#
# Verification:
#   - Versions with a checksums/<version>.txt file in this action are checked
#     against that pinned file, so a changed release asset is refused.
#   - Other versions are checked against the release's checksums file, whose
#     Sigstore signature must verify with cosign (which must be on PATH).
# A mismatch always fails. There is no switch to skip verification.
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/lib.sh
. "$here/lib.sh"

REPO="cloverworks-hq/rumpty-cli"
BASE_URL="https://github.com/${REPO}/releases/download"

VERSION=$(validate_cli_version "$(trim "${INPUT_CLI_VERSION:-1.6.0}")") || exit 1
TAG="v${VERSION}"

case "$(uname -s)" in
  Linux) os=linux ;;
  Darwin) os=darwin ;;
  *)
    err "unsupported runner OS $(uname -s): use a Linux or macOS runner"
    exit 1
    ;;
esac
case "$(uname -m)" in
  x86_64 | amd64) arch=amd64 ;;
  aarch64 | arm64) arch=arm64 ;;
  *)
    err "unsupported runner architecture $(uname -m)"
    exit 1
    ;;
esac

archive="rumpty-cli_${VERSION}_${os}_${arch}.tar.gz"
sums_name="rumpty-cli_${VERSION}_checksums.txt"

base_tmp=${RUNNER_TEMP:-${TMPDIR:-/tmp}}
dir=$(mktemp -d "${base_tmp%/}/rumpty-cli.XXXXXXXX")
mkdir -p "$dir/bin"
installed=false
trap '[ "$installed" = true ] || rm -rf -- "$dir"' EXIT

fetch() {
  # $1 = output file, $2 = URL. HTTPS only, including redirects.
  curl --proto '=https' --tlsv1.2 -fsSL --retry 3 --retry-delay 2 --connect-timeout 20 -o "$1" "$2"
}

echo "Downloading Rumpty CLI ${TAG} (${os}/${arch})"
if ! fetch "$dir/$archive" "${BASE_URL}/${TAG}/${archive}"; then
  err "could not download ${archive} from ${BASE_URL}/${TAG}/ (does release ${TAG} exist?)"
  exit 1
fi

pinned="$here/../checksums/${VERSION}.txt"
if [ -f "$pinned" ]; then
  want=$(expected_sha "$pinned" "$archive") || exit 1
  verify_sha "$dir/$archive" "$want" || exit 1
  echo "Checksum OK (pinned in this action)"
else
  if ! fetch "$dir/$sums_name" "${BASE_URL}/${TAG}/${sums_name}"; then
    err "could not download ${sums_name}; refusing to install an unverified CLI"
    exit 1
  fi
  # The checksums file comes from the same release as the archive, so it only
  # proves integrity. Require its Sigstore signature for authenticity.
  if ! command -v cosign >/dev/null 2>&1; then
    err "cli-version ${VERSION} has no checksum pinned in this action, so its release signature must be verified: add sigstore/cosign-installer before this step, or use the default cli-version"
    exit 1
  fi
  if ! fetch "$dir/$sums_name.sigstore.json" "${BASE_URL}/${TAG}/${sums_name}.sigstore.json"; then
    err "the signature for ${sums_name} is missing; refusing to install"
    exit 1
  fi
  if ! cosign verify-blob \
    --bundle "$dir/$sums_name.sigstore.json" \
    --certificate-identity "https://github.com/${REPO}/.github/workflows/release.yml@refs/tags/${TAG}" \
    --certificate-oidc-issuer "https://token.actions.githubusercontent.com" \
    "$dir/$sums_name" >"$dir/cosign.log" 2>&1; then
    cat "$dir/cosign.log" >&2
    err "signature verification of ${sums_name} failed; refusing to install"
    exit 1
  fi
  echo "Signature OK"
  want=$(expected_sha "$dir/$sums_name" "$archive") || exit 1
  verify_sha "$dir/$archive" "$want" || exit 1
  echo "Checksum OK (release checksums file)"
fi

# Extract only the binary, then make sure it is a regular file.
if ! tar -xzf "$dir/$archive" -C "$dir/bin" rumpty; then
  err "could not extract rumpty from ${archive}"
  exit 1
fi
if [ -L "$dir/bin/rumpty" ] || [ ! -f "$dir/bin/rumpty" ]; then
  err "archive ${archive} does not contain a regular rumpty binary"
  exit 1
fi
chmod 0755 "$dir/bin/rumpty"
rm -f "$dir/$archive" "$dir/$sums_name" "$dir/$sums_name.sigstore.json" "$dir/cosign.log"
installed=true

"$dir/bin/rumpty" --version
if [ -n "${GITHUB_OUTPUT-}" ]; then
  printf 'bin=%s\n' "$dir/bin/rumpty" >>"$GITHUB_OUTPUT"
else
  printf '%s\n' "$dir/bin/rumpty"
fi

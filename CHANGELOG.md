# Changelog

All notable changes to this action. Versions follow [Semantic Versioning](https://semver.org); `v1` points at the latest `v1.x.y`.

## v1.0.0

First release.

- Deploy one or more paths to a RumptyCloud VM through the Rumpty tunnel. No public IP or open port needed. Inputs `api-key` (tunnel) and `ssh-key` (VM login).
- Create the target directory when it's missing.
- Run an optional `after-deploy` script on the VM with `bash -euo pipefail` from the target directory.
- Download Rumpty CLI 1.5.0 by default and verify it against checksums pinned in the action. Other versions (1.5.0 or newer) need `cosign` on the runner to verify the release signature.
- Linux x64 and arm64 runners, and macOS runners.
- Output: `duration`.

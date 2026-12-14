# Changelog

All notable changes to this action. Versions follow [Semantic Versioning](https://semver.org); `v1` points at the latest `v1.x.y`.

## v1.1.0

- Use Rumpty CLI 1.6.0 by default, with its checksums pinned in the action. The CLI verifies the Rumpty SSH edge against a host CA that the Rumpty API publishes over HTTPS, and refuses to connect if it doesn't match. If the API sends no CA, the CLI falls back to trust on first use. Before, the edge's host key was trusted on first use. The VM's own host key is still trusted on first use, inside the verified edge tunnel.
- `cli-version: 1.5.0` is still accepted and still pinned, so workflows that set it keep working without `cosign`. It doesn't verify the edge, so move to 1.6.0.

## v1.0.0

First release.

- Deploy one or more paths to a RumptyCloud VM through the Rumpty tunnel. No public IP or open port needed. Inputs `api-key` (tunnel) and `ssh-key` (VM login).
- Create the target directory when it's missing.
- Run an optional `after-deploy` script on the VM with `bash -euo pipefail` from the target directory.
- Download Rumpty CLI 1.5.0 by default and verify it against checksums pinned in the action. Other versions (1.5.0 or newer) need `cosign` on the runner to verify the release signature.
- Linux x64 and arm64 runners, and macOS runners.
- Output: `duration`.

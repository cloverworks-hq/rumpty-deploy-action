# Security

## Reporting a vulnerability

Please do not open a public issue for security problems.

Report them privately through [GitHub's private vulnerability reporting](https://github.com/cloverworks-hq/rumpty-deploy-action/security/advisories/new). Include the action version, a workflow that shows the problem, and the impact you expect.

We aim to acknowledge reports within 3 business days. Once a fix ships, we publish an advisory and credit you unless you ask us not to.

## How the action protects your deploy

**API key**
- The key is passed only through an environment variable to the step that needs it. It is masked with `::add-mask::` before anything else runs.
- It is never echoed, never written to disk and never sent to the VM. The CLI sends it only to the Rumpty API. The action clears `RUMPTY_API_URL` so the key can't be redirected elsewhere.
- Pass the key from a secret (`${{ secrets.RUMPTY_API_KEY }}`). Like any step, GitHub shows a step's environment in the log, and only secrets are masked there.

**SSH key**
- The VM login uses the `ssh-key` input. Each line is masked, then the key goes into a private `ssh-agent` through stdin. That agent's socket is in a private directory, and the agent is stopped when the step ends.
- The key is never written to disk, never passed to the CLI's environment, and never sent to the VM. Only its signatures go to the VM.
- Use a key just for deploys, authorised only on the VMs this repository deploys to.

**Inputs**
- Every input is treated as untrusted. Inputs reach the scripts as environment variables, never as `${{ }}` text inside a shell script, so they can't inject shell code on the runner.
- `vm`, `workspace` and `target` are checked against strict character sets. `target` must be absolute. Sources must exist and must not look like flags.
- On the VM, the target directory and script paths are passed as separate arguments that the CLI quotes. The after-deploy script is uploaded as a file and run with `bash -euo pipefail`, so its text is never pasted into a command line.
- Output from the VM can't issue workflow commands. Command processing is paused (`::stop-commands::`) while the CLI runs.

**CLI download**
- The action downloads a pinned Rumpty CLI release over HTTPS and checks its SHA-256 before running it. For the default version, the checksums are pinned in this repository (`checksums/`), so a changed release asset is refused.
- For other `cli-version` values, the action checks the release's checksums file, and refuses to continue unless `cosign` verifies that file's Sigstore signature from the CLI's release workflow. Versions older than 1.5.0 are refused.
- There is no option to skip verification.

**Runner**
- The CLI's short-lived SSH certificate, key and `known_hosts` live in a private temporary directory that is deleted when the step ends. The OS keychain is not used. A saved `rumpty login` on a self-hosted runner is not used. If the job is killed mid-step, that directory can stay behind in `RUNNER_TEMP` until the runner cleans it.
- This repository's own workflows pin third-party actions by commit SHA and use read-only `GITHUB_TOKEN` permissions.

## Known limitations

- **Host keys are trusted on first use, on every run.** The CLI connects with `StrictHostKeyChecking=accept-new`, and each run starts with an empty `known_hosts`. Someone who can intercept the runner's connection to the Rumpty edge (for example hostile DNS or egress on a self-hosted runner) could impersonate the edge and the VM, receive the uploaded files and the after-deploy script, and report success. The API key is not exposed this way, because it only goes to the API over TLS. Neither is the SSH private key, because SSH only sends signatures. Pinning host keys would need support in the CLI.
- **Uploads are not atomic.** See the README.

## Recommendations

- Pin this action to a full commit SHA if your policy requires it.
- Use one API key per repository, with an expiry, and revoke it when it's no longer needed. A key can act in every workspace you belong to.
- On `pull_request` from forks, secrets are not available. Don't work around this with `pull_request_target` plus a checkout of the fork's code: that hands your key to untrusted code.

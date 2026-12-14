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
- The VM login uses the `ssh-key` input. Each line is masked, then the key goes into a private `ssh-agent` through stdin.
- The agent's socket is in a private directory. The agent doesn't inherit the API key. It is stopped when the step ends, and the key it holds expires after an hour in case the step is killed first.
- The action doesn't write the key to disk or send it to the VM; only signatures go to the VM. The CLI, ssh and rsync don't get it in their environment, but they run as the same user as the step, like any action.
- Pass it from a secret (`${{ secrets.RUMPTY_SSH_KEY }}`). A value from a step output or variable is printed in the step's environment before the action can mask it.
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
- The CLI's short-lived SSH certificate, key and `known_hosts` live in a private temporary directory that is deleted when the step ends. The OS keychain is not used. A saved `rumpty login` on a self-hosted runner is not used. If the job is killed mid-step, that directory, and the agent with its socket under `/tmp/rda.*`, can stay behind until the runner cleans them up. The agent drops the key after an hour regardless.
- This repository's own workflows pin third-party actions by commit SHA and use read-only `GITHUB_TOKEN` permissions.

## Known limitations

- **The Rumpty SSH edge is verified; the VM's own host key is trusted on first use.** With CLI 1.6.0 or newer (the default), the Rumpty SSH edge is verified against a host CA that the Rumpty API publishes over HTTPS. The CLI checks the edge strictly (`StrictHostKeyChecking=yes` with a private `known_hosts`; these options override the host-key settings in `~/.ssh/config`) and refuses to connect if the edge's certificate doesn't match. That stops someone who can intercept the runner's connection (for example hostile DNS or egress on a self-hosted runner) from posing as the edge and receiving your files and after-deploy script. The VM's own host key is still trusted on first use, because each run starts with an empty `known_hosts`, but that connection only runs inside the verified edge tunnel.
  - If the API response carries no host CA, CLI 1.6.0 falls back to trust on first use for the edge as well. The Rumpty API publishes the CA, so this only matters if that changes.
  - `cli-version: 1.5.0` is still accepted, so existing workflows that pin it keep working, but 1.5.0 trusts the edge on first use too. Use 1.6.0 or newer.
  - In every case the API key is not exposed, because it only goes to the API over TLS, and neither is the SSH private key, because SSH only sends signatures.
- **Self-hosted runners: the runner user's `~/.ssh/config` applies to the VM login.** The CLI passes no `ForwardAgent` or `IdentityAgent` options, so a config with `ForwardAgent yes` would let the VM request signatures with the deploy key during the step. An `IdentityAgent` setting would bypass the action's agent. The runner user's own keys are also offered. GitHub-hosted runners have no such config.
- **Uploads are not atomic.** See the README.

## Recommendations

- Pin this action to a full commit SHA if your policy requires it.
- Use one API key per repository, with an expiry, and revoke it when it's no longer needed. A key can act in every workspace you belong to.
- On `pull_request` from forks, secrets are not available. Don't work around this with `pull_request_target` plus a checkout of the fork's code: that hands your key to untrusted code.

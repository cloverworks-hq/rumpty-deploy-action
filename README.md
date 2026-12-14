# Rumpty Deploy

A GitHub Action that deploys files to a [RumptyCloud](https://rumptycloud.com) VM and runs a script there afterwards.

RumptyCloud VMs have no public IP by default, so actions that SSH to port 22 (such as `appleboy/scp-action`) time out. This action uses the [Rumpty CLI](https://github.com/cloverworks-hq/rumpty-cli) instead. The CLI opens the Rumpty tunnel with your API key and a short-lived certificate, then logs in to the VM with an SSH key installed on it. You don't need a public IP or an open port.

## Quick start

1. [Create an API key](#create-an-api-key) and add it to your repository as the secret `RUMPTY_API_KEY` (**Settings → Secrets and variables → Actions**).
2. [Set up a deploy SSH key](#set-up-a-deploy-ssh-key) and add its private key as the secret `RUMPTY_SSH_KEY`.
3. Add a workflow:

```yaml
name: Deploy

on:
  push:
    branches: [main]

jobs:
  deploy:
    runs-on: ubuntu-latest
    concurrency: deploy-web-1
    steps:
      - uses: actions/checkout@v4
        with:
          persist-credentials: false

      - name: Build
        run: npm ci && npm run build

      - uses: cloverworks-hq/rumpty-deploy-action@v1
        with:
          api-key: ${{ secrets.RUMPTY_API_KEY }}
          ssh-key: ${{ secrets.RUMPTY_SSH_KEY }}
          workspace: my-workspace-slug
          vm: web-1
          source: dist/
          target: /var/www/web-1
          after-deploy: sudo systemctl reload nginx
```

## Inputs

| Input | Required | Default | Description |
|---|---|---|---|
| `api-key` | yes | | Rumpty API key. Always pass it from a secret. |
| `ssh-key` | yes | | Unencrypted SSH private key whose public key is in the guest user's `authorized_keys` on the VM. Always pass it from a secret. |
| `workspace` | yes | | Workspace slug the VM belongs to. |
| `vm` | yes | | VM name or id. |
| `source` | yes | | Local paths to upload, one per line, relative to the workspace. |
| `target` | yes | | Absolute directory on the VM. Created if missing. |
| `after-deploy` | no | | Script to run on the VM after the upload. |
| `cli-version` | no | `1.6.0` | [Rumpty CLI release](https://github.com/cloverworks-hq/rumpty-cli/releases) to use. |

## Outputs

| Output | Description |
|---|---|
| `duration` | Seconds the deploy took (upload and after-deploy). |

## How it works

1. Downloads the Rumpty CLI release for the runner (Linux x64/arm64 or macOS) and verifies its SHA-256 against checksums pinned in this action. A download that doesn't match is refused. For a `cli-version` with no pinned checksums, the release's signature must verify with `cosign`, so add [`sigstore/cosign-installer`](https://github.com/sigstore/cosign-installer) before this step.
2. Creates `target` on the VM if it's missing. If the guest user can't create it (for example under `/var/www`), the action uses passwordless `sudo` to create it and hands it to the guest user.
3. Copies each `source` into `target`. The CLI uses rsync, and falls back to scp when rsync is missing.
4. Uploads `after-deploy` as a file to the guest user's home directory, runs it with `bash -euo pipefail` from the `target` directory, then deletes it. If the connection drops before it runs, the file can stay behind as `~/.rumpty-after-deploy-*.sh`.

The step fails with a clear message when any of these fail. The remote output is shown in the job log.

### Sources

- `dist` copies the directory itself, so you get `target/dist/...`.
- `dist/` copies its contents, so you get `target/...`. This follows rsync's rules. If the VM has no rsync and the CLI falls back to scp, a trailing slash is ignored and the directory itself is copied.
- List several paths on separate lines. Globs are not expanded. Paths must exist, must not start with `-`, and must not contain `:`.
- Relative paths resolve against the workspace (`GITHUB_WORKSPACE`). `defaults.run.working-directory` doesn't apply. Absolute paths work too, but `/` is refused.
- Upload only build output. A directory that holds `.git` also uploads `.git/config`, which contains the checkout token unless `actions/checkout` uses `persist-credentials: false`. The action warns when that happens.
- rsync copies symlinks as symlinks. The scp fallback follows them, and copies whatever they point to.

### Target

`target` must be an absolute path made of letters, digits and `. _ / @ + = , -`. It can't contain spaces, quotes or shell characters, `.` or `..` segments, `//`, or segments that start with `-`, and it can't be `/`.

### Deploys are not atomic

Files are copied in place, and files you delete from the source stay on the VM. A failed copy can leave the target half updated. Two runs deploying to the same VM at once interleave. Add `concurrency: deploy-<vm>` to the job to serialise them. For atomic deploys, upload into a new release directory and switch a symlink in `after-deploy`.

### After-deploy

- The script reaches the VM byte for byte. Quotes, `$`, backticks and multiple lines are all safe.
- It runs with `bash -euo pipefail`, so the first failing command stops it and fails the step with the script's exit code.
- It runs as the VM's guest user. Use `sudo` for system changes. The guest user's login shell must be POSIX-compatible (bash, dash or sh), which is the default on Ubuntu and Debian.
- It is not a login shell, so tools that `~/.profile` adds to `PATH` (such as nvm) need their full path or `bash -lc '...'`.
- GitHub expands `${{ ... }}` expressions in your workflow before the action runs. Don't put secrets into the script that way unless you mean to send them to the VM.

## Examples

### Node app behind nginx

Deploy the app, install Node and nginx on the first run, and restart the app on every deploy.

```yaml
      - uses: cloverworks-hq/rumpty-deploy-action@v1
        with:
          api-key: ${{ secrets.RUMPTY_API_KEY }}
          ssh-key: ${{ secrets.RUMPTY_SSH_KEY }}
          workspace: my-workspace-slug
          vm: web-1
          source: |
            server.js
            package.json
            package-lock.json
            deploy/
          target: /srv/app
          after-deploy: |
            if ! command -v node >/dev/null || ! command -v nginx >/dev/null; then
              sudo apt-get update -qq
              sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq nodejs npm nginx
            fi
            npm ci --omit=dev
            sudo install -m 0644 app.service /etc/systemd/system/app.service
            sudo install -m 0644 nginx.conf /etc/nginx/sites-available/app
            sudo ln -sf /etc/nginx/sites-available/app /etc/nginx/sites-enabled/default
            sudo systemctl daemon-reload
            sudo systemctl enable app
            sudo systemctl restart app
            sudo nginx -t && sudo systemctl reload nginx
```

`deploy/` holds `app.service` (a systemd unit that runs `node /srv/app/server.js`) and `nginx.conf`, which proxies port 80 to the app:

```nginx
server {
    listen 80 default_server;
    location / {
        proxy_pass http://127.0.0.1:3000;
        proxy_set_header Host $host;
    }
}
```

The trailing slash on `deploy/` puts both files directly in `/srv/app`. To reach the app from the internet, [expose port 80](https://docs.rumptycloud.com/virtual-machines/settings#exposed-ports) on the VM (`rumpty vm expose`).

### Docker Compose

```yaml
      - uses: cloverworks-hq/rumpty-deploy-action@v1
        with:
          api-key: ${{ secrets.RUMPTY_API_KEY }}
          ssh-key: ${{ secrets.RUMPTY_SSH_KEY }}
          workspace: my-workspace-slug
          vm: app-1
          source: |
            compose.yaml
            .env.production
          target: /srv/stack
          after-deploy: |
            mv .env.production .env
            sudo docker compose pull
            sudo docker compose up -d --remove-orphans
            sudo docker image prune -f
```

Install Docker on the VM once first (`curl -fsSL https://get.docker.com | sudo sh`). The script runs from `target`, so `docker compose` finds `compose.yaml`.

### Several VMs

```yaml
jobs:
  deploy:
    runs-on: ubuntu-latest
    strategy:
      max-parallel: 1        # one VM at a time; remove to deploy all at once
      matrix:
        vm: [web-1, web-2, web-3]
    steps:
      - uses: actions/checkout@v4
        with:
          persist-credentials: false
      - run: npm ci && npm run build
      - uses: cloverworks-hq/rumpty-deploy-action@v1
        with:
          api-key: ${{ secrets.RUMPTY_API_KEY }}
          ssh-key: ${{ secrets.RUMPTY_SSH_KEY }}
          workspace: my-workspace-slug
          vm: ${{ matrix.vm }}
          source: dist/
          target: /var/www/app
          after-deploy: sudo systemctl reload nginx
```

## Set up a deploy SSH key

The Rumpty certificate only opens the tunnel. The VM itself still checks the SSH key, as it does for `rumpty ssh`. Make a key just for deploys, without a passphrase:

```bash
ssh-keygen -t ed25519 -N '' -C github-deploy -f rumpty-deploy
```

Then authorise the public key on each VM:

- For a new VM, add it to your account (`rumpty ssh-key add`) and pass it to `rumpty vm create --ssh-key`.
- For an existing VM, append it to the guest user's `~/.ssh/authorized_keys`:

  ```bash
  rumpty exec web-1 -- sh -c 'umask 077; mkdir -p ~/.ssh; f=~/.ssh/authorized_keys
    if [ -s "$f" ] && [ -n "$(tail -c1 "$f")" ]; then echo >> "$f"; fi
    printf "%s\n" "$1" >> "$f"' _ "$(cat rumpty-deploy.pub)"
  ```

Add the contents of `rumpty-deploy` (the private key) to your repository as the secret `RUMPTY_SSH_KEY`, then delete the local copy. The action loads it into a private `ssh-agent` for the step and doesn't write it to disk.

## Create an API key

In the console, open **Manage Profile → My profile → Personal API keys**, name the key (for example `github-deploy`), choose an expiry and copy the token. It is shown only once. Or use the CLI:

```bash
rumpty api-key create "github-deploy" --expires-days 90
```

Add the token to your repository as the secret `RUMPTY_API_KEY`. The action needs the `runtime.connect` permission, plus `workspace.read` when you pass a VM id. Both are in the default set. See [API keys](https://docs.rumptycloud.com/settings/api-keys).

An API key can act in every workspace you belong to. Use one key per repository, give it an expiry, and revoke it when the repository no longer deploys.

## Pinning

`@v1` follows compatible releases. For the strongest supply-chain guarantee, pin the action to a full commit SHA:

```yaml
      - uses: cloverworks-hq/rumpty-deploy-action@<commit-sha> # v1.1.0
```

## Security

See [SECURITY.md](SECURITY.md) for how the action handles the key, the inputs and the CLI download, and how to report a vulnerability.

The Rumpty SSH edge is verified against a host CA that the Rumpty API publishes over HTTPS (CLI 1.6.0 or newer, the default), and the CLI refuses to connect if it doesn't match. If the API ever sends no CA, the CLI falls back to trusting the edge on first use; see [SECURITY.md](SECURITY.md#known-limitations). The VM's own host key is still trusted on first use, but only inside the verified edge tunnel. On self-hosted runners, the runner user's `~/.ssh/config` applies to the VM login; see [SECURITY.md](SECURITY.md#known-limitations).

## License

[Apache 2.0](LICENSE)

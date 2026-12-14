#!/usr/bin/env bash
# Copies the sources to the VM and runs the after-deploy script there.
#
# The API key arrives only in $RUMPTY_API_KEY. It is masked first, never
# echoed, never written to disk, and read by the CLI from the environment.
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/lib.sh
. "$here/lib.sh"

start=$SECONDS

# Pasted secrets often end with a newline; the CLI trims it too.
key=$(trim "${RUMPTY_API_KEY-}")
if [ -z "$key" ]; then
  err "input 'api-key' is empty: pass it from a secret, e.g. api-key: \${{ secrets.RUMPTY_API_KEY }}"
  exit 1
fi
if has_ctrl "$key"; then
  # Do not print anything derived from the key.
  err "input 'api-key' contains a newline or control character; check the secret value"
  exit 1
fi
printf '::add-mask::%s\n' "$key"
export RUMPTY_API_KEY="$key"
unset key

# The SSH private key logs in to the VM itself (the Rumpty certificate only
# opens the tunnel). It is masked line by line, loaded into a private
# ssh-agent from stdin, and never written to disk or passed to the CLI.
ssh_key=${INPUT_SSH_KEY-}
unset INPUT_SSH_KEY
ssh_key=${ssh_key//$'\r'/}
if [ -z "$(trim "$ssh_key")" ]; then
  err "input 'ssh-key' is empty: pass a private key whose public key is on the VM, e.g. ssh-key: \${{ secrets.RUMPTY_SSH_KEY }}"
  exit 1
fi
HAS_SSH_KEY=true
# Mask each line. No here-string or here-doc: bash may back those with a temp
# file, which would put the key on disk. Header lines and very short
# fragments are skipped so they don't blank unrelated log text.
old_ifs=$IFS
IFS=$'\n'
set -f
for line in $ssh_key; do
  line=$(trim "$line")
  case $line in -----*) continue ;; esac
  [ "${#line}" -ge 8 ] && printf '::add-mask::%s\n' "$line"
done
set +f
IFS=$old_ifs

validate_inputs || exit 1

RUMPTY=${RUMPTY_BIN-}
if [ -z "$RUMPTY" ] || [ ! -x "$RUMPTY" ]; then
  err "Rumpty CLI binary not found; the install step did not run"
  exit 1
fi

# The CLI reads the key and workspace from the environment. Always talk to the
# official API so the key cannot be redirected by a stray RUMPTY_API_URL.
export RUMPTY_WORKSPACE="$WS"
unset RUMPTY_API_URL RUMPTY_LOG_LEVEL
export RUMPTY_NO_UPDATE_NOTIFIER=1
# Keep the ephemeral SSH key out of the OS keychain (macOS runners).
export RUMPTY_NO_KEYCHAIN=1

# Keep the CLI's ephemeral SSH certificate, key and known_hosts in a private
# temp dir that is removed afterwards, so nothing is left on the runner and no
# saved login on a self-hosted runner is picked up.
umask 077
base_tmp=${RUNNER_TEMP:-${TMPDIR:-/tmp}}
work=$(mktemp -d "${base_tmp%/}/rumpty-deploy.XXXXXXXX")
export XDG_CONFIG_HOME="$work/config" TMPDIR="$work/tmp"
mkdir -p "$XDG_CONFIG_HOME" "$TMPDIR"
agent_dir=""
cleanup() {
  if [ -n "${SSH_AGENT_PID-}" ]; then kill "$SSH_AGENT_PID" 2>/dev/null || true; fi
  rm -rf -- "$work" ${agent_dir:+"$agent_dir"}
}
trap cleanup EXIT

if ! command -v ssh-agent >/dev/null 2>&1 || ! command -v ssh-add >/dev/null 2>&1; then
  err "ssh-agent and ssh-add are needed on the runner (OpenSSH client)"
  exit 1
fi
unset SSH_AUTH_SOCK SSH_AGENT_PID
# Unix socket paths are limited to ~100 bytes, so the agent gets a short
# private directory of its own instead of one under RUNNER_TEMP.
agent_dir=$(mktemp -d /tmp/rda.XXXXXXXX)
# The agent must not inherit the API key, and the key it holds expires on its
# own if the job is killed before cleanup runs.
if ! agent_env=$(env -u RUMPTY_API_KEY ssh-agent -s -a "$agent_dir/agent.sock" 2>"$work/ssh-agent.log"); then
  err "could not start ssh-agent: $(head -c 200 "$work/ssh-agent.log" | tr -d '\n')"
  exit 1
fi
eval "$agent_env" >/dev/null
if ! printf '%s\n' "$ssh_key" | SSH_ASKPASS_REQUIRE=never ssh-add -q -t 3600 - 2>"$work/ssh-add.log"; then
  err "input 'ssh-key' could not be loaded: it must be an unencrypted OpenSSH or PEM private key ($(head -c 200 "$work/ssh-add.log" | tr -d '\n'))"
  exit 1
fi
unset ssh_key

# Remote output must not be able to issue workflow commands (::set-output::,
# ::add-mask::, ...). Pause command processing around every CLI call.
stop_token=$(random_hex)
run_cli() {
  local rc=0
  printf '::stop-commands::%s\n' "$stop_token"
  "$RUMPTY" "$@" </dev/null || rc=$?
  printf '::%s::\n' "$stop_token"
  return "$rc"
}

fail() {
  echo "::endgroup::"
  err "$1"
  exit 1
}

# 1. Make sure the target directory exists and is writable by the guest user.
#    Arguments are passed separately, so the CLI quotes each one for the
#    remote shell; nothing from the inputs is spliced into the script text.
# shellcheck disable=SC2016 # expanded on the VM, not here
ensure_dir='set -eu
t=$1
me=$(id -un)
if [ -d "$t" ]; then
  if [ -w "$t" ]; then exit 0; fi
  echo "rumpty-deploy: $t exists but $me cannot write to it. Run once on the VM: sudo chown $me: $t" >&2
  exit 3
fi
if [ -e "$t" ]; then
  echo "rumpty-deploy: $t exists and is not a directory" >&2
  exit 3
fi
if mkdir -p -- "$t" 2>/dev/null; then exit 0; fi
if sudo -n true 2>/dev/null && sudo -n mkdir -p -- "$t" && sudo -n chown -- "$me:$(id -gn)" "$t"; then exit 0; fi
echo "rumpty-deploy: cannot create $t as $me (no permission and no passwordless sudo)" >&2
exit 3'

echo "::group::Prepare $TARGET on $VM"
run_cli exec "$VM" -- bash -c "$ensure_dir" rumpty-deploy "$TARGET" ||
  fail "could not prepare target directory $TARGET on VM $VM (see the output above)"
echo "::endgroup::"

# 2. Copy each source into the target directory.
for src in "${SOURCES[@]}"; do
  echo "::group::Copy $src to $VM:$TARGET/"
  run_cli copy -- "$src" "$VM:$TARGET/" ||
    fail "copying $src to $VM:$TARGET/ failed (see the output above)"
  echo "::endgroup::"
done

# 3. Run the after-deploy script, if any. It is sent as a file and run with
#    bash -euo pipefail from the target directory, then deleted, so quotes,
#    $ and multi-line scripts reach the VM unchanged.
after=${INPUT_AFTER_DEPLOY-}
if [ -n "$(trim "$after")" ]; then
  local_script="$work/after-deploy.sh"
  printf '%s\n' "$after" >"$local_script"
  remote_name=".rumpty-after-deploy-$(random_hex).sh"

  echo "::group::Upload after-deploy script"
  run_cli copy -- "$local_script" "$VM:$remote_name" ||
    fail "uploading the after-deploy script to $VM failed (see the output above)"
  echo "::endgroup::"

  # shellcheck disable=SC2016 # expanded on the VM, not here
  runner='script="$HOME/$2"
rc=0
if cd -- "$1"; then
  bash -euo pipefail -- "$script" || rc=$?
else
  rc=1
fi
rm -f -- "$script"
exit "$rc"'

  echo "::group::Run after-deploy on $VM"
  rc=0
  run_cli exec "$VM" -- bash -c "$runner" rumpty-after-deploy "$TARGET" "$remote_name" || rc=$?
  echo "::endgroup::"
  if [ "$rc" -eq 255 ]; then
    err "could not run after-deploy on $VM: the connection failed (exit 255). The uploaded script may remain at ~/$remote_name on the VM"
    exit "$rc"
  elif [ "$rc" -ne 0 ]; then
    err "after-deploy failed on $VM with exit code $rc (see 'Run after-deploy' above)"
    exit "$rc"
  fi
fi

duration=$((SECONDS - start))
if [ -n "${GITHUB_OUTPUT-}" ]; then
  printf 'duration=%s\n' "$duration" >>"$GITHUB_OUTPUT"
fi
echo "Deployed to $VM:$TARGET in ${duration}s"

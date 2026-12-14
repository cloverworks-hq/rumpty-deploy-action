#!/usr/bin/env bash
# Self-tests that need no secrets and no network.
#   - input validation (lib.sh)
#   - checksum helpers
#   - deploy.sh end to end against a stub CLI that runs the "remote" side
#     locally: quoting, special characters, failure exit codes, cleanup and
#     that the API key is never printed.
set -uo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=scripts/lib.sh
. "$root/scripts/lib.sh"

pass=0
failed=0
ok() {
  pass=$((pass + 1))
  printf 'ok   %s\n' "$1"
}
bad() {
  failed=$((failed + 1))
  printf 'FAIL %s\n' "$1"
}

tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp" || exit 1
mkdir -p dist/sub
echo hello >dist/index.html
echo nested >dist/sub/a.txt
echo app >server.js

# --- validation ---------------------------------------------------------------

# expect_valid <name> VAR=value... : validate_inputs must succeed.
expect_valid() {
  local name=$1
  shift
  if (
    unset INPUT_VM INPUT_WORKSPACE INPUT_TARGET INPUT_SOURCE INPUT_CLI_VERSION HAS_API_KEY RUMPTY_API_KEY HAS_SSH_KEY INPUT_SSH_KEY
    for kv in "$@"; do export "${kv?}"; done
    validate_inputs
  ) 2>/dev/null; then ok "$name"; else bad "$name"; fi
}
# expect_invalid <name> <message fragment> VAR=value...
expect_invalid() {
  local name=$1 want=$2 out
  shift 2
  if out=$(
    unset INPUT_VM INPUT_WORKSPACE INPUT_TARGET INPUT_SOURCE INPUT_CLI_VERSION HAS_API_KEY RUMPTY_API_KEY HAS_SSH_KEY INPUT_SSH_KEY
    for kv in "$@"; do export "${kv?}"; done
    validate_inputs 2>&1
  ); then
    bad "$name (accepted)"
  elif [[ $out != *"$want"* ]]; then
    bad "$name (message: $out)"
  else
    ok "$name"
  fi
}

base=(HAS_API_KEY=true HAS_SSH_KEY=true INPUT_WORKSPACE=acme-01 INPUT_VM=web-1 INPUT_TARGET=/srv/app INPUT_SOURCE=dist)

expect_valid "valid inputs" "${base[@]}"
expect_valid "multiple sources with blanks and CRLF" "${base[@]}" "INPUT_SOURCE=$(printf ' dist/ \r\n\nserver.js\n')"
expect_valid "target trailing slash" "${base[@]}" INPUT_TARGET=/srv/app/
expect_valid "cli version with v" "${base[@]}" INPUT_CLI_VERSION=v1.5.0
expect_valid "vm uid" "${base[@]}" INPUT_VM=01a0f81f-941b-7421-bb05-3dc15397769c
expect_valid "keys via env" INPUT_WORKSPACE=acme INPUT_VM=web INPUT_TARGET=/srv INPUT_SOURCE=dist RUMPTY_API_KEY=x INPUT_SSH_KEY=y

expect_invalid "empty target" "'target' is required" "${base[@]}" INPUT_TARGET=
expect_invalid "whitespace target" "'target' is required" "${base[@]}" "INPUT_TARGET=   "
expect_invalid "relative target" "absolute path" "${base[@]}" INPUT_TARGET=srv/app
expect_invalid "tilde target" "absolute path" "${base[@]}" "INPUT_TARGET=~/app"
expect_invalid "root target" "must not be '/'" "${base[@]}" INPUT_TARGET=/
expect_invalid "target with space" "may only contain" "${base[@]}" "INPUT_TARGET=/srv/my app"
expect_invalid "target with subshell" "may only contain" "${base[@]}" "INPUT_TARGET=/srv/\$(id)"
expect_invalid "target with quote" "may only contain" "${base[@]}" "INPUT_TARGET=/srv/a'b"
expect_invalid "target with semicolon" "may only contain" "${base[@]}" "INPUT_TARGET=/srv;rm"
expect_invalid "target with newline" "may only contain" "${base[@]}" "INPUT_TARGET=/srv"$'\n'"x/y"
expect_invalid "target with dotdot" "'..'" "${base[@]}" INPUT_TARGET=/srv/../etc
expect_invalid "target dot segment" "'.' or '..'" "${base[@]}" INPUT_TARGET=/.
expect_invalid "target dot slash" "'.' or '..'" "${base[@]}" INPUT_TARGET=/./
expect_invalid "target trailing dot" "'.' or '..'" "${base[@]}" INPUT_TARGET=/srv/.
expect_invalid "target empty segment" "empty segments" "${base[@]}" INPUT_TARGET=//srv
expect_invalid "target dash segment" "starting with '-'" "${base[@]}" INPUT_TARGET=/-rf
expect_invalid "source root" "source '/' is not allowed" "${base[@]}" INPUT_SOURCE=/
expect_invalid "cli version too old" "1.5.0 or newer" "${base[@]}" INPUT_CLI_VERSION=1.4.9
expect_invalid "cli version 0.x" "1.5.0 or newer" "${base[@]}" INPUT_CLI_VERSION=0.0.10
expect_valid "cli version newer" "${base[@]}" INPUT_CLI_VERSION=1.10.0
expect_valid "cli version major" "${base[@]}" INPUT_CLI_VERSION=2.0.0
expect_invalid "missing source input" "'source' is required" "${base[@]}" INPUT_SOURCE=
expect_invalid "blank source lines" "'source' is required" "${base[@]}" "INPUT_SOURCE=$(printf '\n  \n')"
expect_invalid "missing source path" "does not exist" "${base[@]}" INPUT_SOURCE=nope
expect_invalid "one of several missing" "does not exist" "${base[@]}" "INPUT_SOURCE=$(printf 'dist\nnope')"
expect_invalid "source like a flag" "must not start with '-'" "${base[@]}" INPUT_SOURCE=--help
expect_invalid "source with colon" "must not contain ':'" "${base[@]}" INPUT_SOURCE=evil:/etc
expect_invalid "empty vm" "'vm' is required" "${base[@]}" INPUT_VM=
expect_invalid "vm like a flag" "'vm' must be" "${base[@]}" INPUT_VM=--help
expect_invalid "vm with colon" "'vm' must be" "${base[@]}" INPUT_VM=a:b
expect_invalid "vm with space" "'vm' must be" "${base[@]}" "INPUT_VM=a b"
expect_invalid "empty workspace" "'workspace' is required" "${base[@]}" INPUT_WORKSPACE=
expect_invalid "workspace injection" "'workspace' must be" "${base[@]}" "INPUT_WORKSPACE=x;id"
expect_invalid "missing api key" "'api-key' is required" INPUT_WORKSPACE=acme INPUT_VM=web INPUT_TARGET=/srv INPUT_SOURCE=dist HAS_API_KEY=false HAS_SSH_KEY=true
expect_invalid "missing ssh key" "'ssh-key' is required" INPUT_WORKSPACE=acme INPUT_VM=web INPUT_TARGET=/srv INPUT_SOURCE=dist HAS_API_KEY=true HAS_SSH_KEY=false
expect_invalid "bad cli version" "'cli-version'" "${base[@]}" INPUT_CLI_VERSION=latest
expect_invalid "cli version path" "'cli-version'" "${base[@]}" "INPUT_CLI_VERSION=1.5.0/../../x"

out=$(err "100% done"$'\n'"::warning::x" 2>&1)
if [ "$out" = "::error title=rumpty-deploy::100%25 done%0A::warning::x" ]; then ok "err escapes % and newlines"; else bad "err escaping: $out"; fi

# --- checksums ----------------------------------------------------------------

printf 'abc' >blob
abc_sha=ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
printf '%s  blob\n%s  other\n' "$abc_sha" "$(printf '0%.0s' $(seq 64))" >sums
if want=$(expected_sha sums blob) && [ "$want" = "$abc_sha" ] && verify_sha blob "$want" 2>/dev/null; then ok "checksum match"; else bad "checksum match"; fi
if verify_sha blob "$(printf 'f%.0s' $(seq 64))" 2>/dev/null; then bad "checksum mismatch refused"; else ok "checksum mismatch refused"; fi
if expected_sha sums missing 2>/dev/null; then bad "missing entry refused"; else ok "missing entry refused"; fi
printf 'nothex  blob\n' >badsums
if expected_sha badsums blob 2>/dev/null; then bad "malformed entry refused"; else ok "malformed entry refused"; fi
for f in "$root"/checksums/*.txt; do
  if awk 'NF != 2 || $1 !~ /^[0-9a-f]{64}$/ { bad = 1 } END { exit bad }' "$f"; then ok "pinned $(basename "$f") well formed"; else bad "pinned $(basename "$f") malformed"; fi
done

# --- deploy.sh against a stub CLI -----------------------------------------------

# The stub plays both the CLI and the VM. "copy" uses rsync like the real CLI;
# "exec" runs the argv directly, which is what the remote shell gets after the
# CLI quotes each argument. Remote relative paths resolve against $FAKE_HOME.
stub="$tmp/rumpty"
cat >"$stub" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$STUB_LOG"
[ -n "${RUMPTY_API_KEY:-}" ] || { echo "stub: no api key in env" >&2; exit 90; }
[ "${RUMPTY_WORKSPACE:-}" = "acme" ] || { echo "stub: workspace not set" >&2; exit 91; }
[ -n "${XDG_CONFIG_HOME:-}" ] && [ -d "$XDG_CONFIG_HOME" ] || { echo "stub: no private config dir" >&2; exit 92; }
[ -z "${RUMPTY_API_URL:-}" ] || { echo "stub: api url not cleared" >&2; exit 93; }
[ -z "${INPUT_SSH_KEY+x}" ] || { echo "stub: ssh key leaked into the CLI env" >&2; exit 97; }
[ -S "${SSH_AUTH_SOCK:-}" ] && ssh-add -l >/dev/null || { echo "stub: no key in ssh-agent" >&2; exit 98; }
case $SSH_AUTH_SOCK in */caller-agent.sock) echo "stub: caller's agent used" >&2; exit 99 ;; esac
printf '%s\n' "$SSH_AGENT_PID" >"$STUB_LOG.agent"
[ "${RUMPTY_NO_KEYCHAIN:-}" = 1 ] || { echo "stub: keychain not disabled" >&2; exit 94; }
case ${TMPDIR:-} in "$XDG_CONFIG_HOME"/../tmp) ;; *) [ "$(dirname "$TMPDIR")" = "$(dirname "$XDG_CONFIG_HOME")" ] || { echo "stub: TMPDIR not private" >&2; exit 95; } ;; esac
[ "$RUMPTY_API_KEY" = "$(printf '%s' "$RUMPTY_API_KEY" | tr -d '[:space:]')" ] || { echo "stub: key not trimmed" >&2; exit 96; }
echo "::warning::injected by remote output"
cmd=$1; shift
case $cmd in
  copy)
    [ "$1" = "--" ] && shift
    src=$1 dest=${2#*:}
    case $dest in /*) ;; *) dest="$FAKE_HOME/$dest" ;; esac
    rsync -a "$src" "$dest"
    ;;
  exec)
    shift # vm
    [ "$1" = "--" ] && shift
    cd "$FAKE_HOME"
    HOME="$FAKE_HOME" "$@"
    ;;
  *) exit 99 ;;
esac
STUB
chmod +x "$stub"

KEY="rk_test_$(random_hex)"
ssh-keygen -q -t ed25519 -N '' -C test -f "$tmp/id_test"
SSH_KEY=$(cat "$tmp/id_test")
SSH_KEY_LINE=$(sed -n 2p "$tmp/id_test")
run_deploy() {
  # $1 = after-deploy script; extra VAR=value pairs follow.
  local after=$1
  shift
  rm -rf "${tmp:?}/home" "$tmp/out" "$tmp/gh_output"
  mkdir -p "$tmp/home"
  : >"$tmp/log"
  (
    export STUB_LOG="$tmp/log" FAKE_HOME="$tmp/home" RUMPTY_BIN="$stub"
    export RUMPTY_API_KEY="$KEY" RUMPTY_API_URL=https://attacker.invalid INPUT_SSH_KEY="$SSH_KEY"
    export SSH_AUTH_SOCK="$tmp/caller-agent.sock" SSH_AGENT_PID=1
    export INPUT_WORKSPACE=acme INPUT_VM=web-1 INPUT_TARGET="$tmp/home/srv/app"
    export INPUT_SOURCE=$'dist\nserver.js' INPUT_AFTER_DEPLOY="$after"
    export GITHUB_OUTPUT="$tmp/gh_output" RUNNER_TEMP="$tmp/runner"
    mkdir -p "$RUNNER_TEMP"
    for kv in "$@"; do export "${kv?}"; done
    "$root/scripts/deploy.sh"
  ) >"$tmp/out" 2>&1
}

# check <name> <command...>: record the command's result.
check() {
  local name=$1
  shift
  if "$@"; then ok "$name"; else bad "$name"; fi
}
no_remote_script() { ! compgen -G "$tmp/home/.rumpty-after-deploy-*" >/dev/null; }
out_has() { grep -qe "$1" "$tmp/out"; }

# Paths in INPUT_TARGET must pass validation, so skip if $tmp would not.
if [[ ! $tmp =~ ^/[A-Za-z0-9._/@+=,-]*$ ]]; then
  echo "skip: temp dir $tmp has characters the target validator rejects"
else
  # Happy path with an after-deploy full of quoting hazards.
  tricky=$(
    cat <<'SCRIPT'
set -x
echo "dollar: $HOME" > out.txt
echo 'single '\''quote'\''' >> out.txt
echo 'back`tick` $(not run) "dq" ; & | > < %0A ::error::x' >> out.txt
printf "%s\n" "multi
line" >> out.txt
pwd >> out.txt
test -f dist/index.html
SCRIPT
  )
  if run_deploy "$tricky"; then ok "deploy succeeds"; else bad "deploy succeeds: $(cat "$tmp/out")"; fi
  check "sources copied" test -f "$tmp/home/srv/app/dist/sub/a.txt" -a -f "$tmp/home/srv/app/server.js"
  # shellcheck disable=SC2016 # literal text expected in the output
  expected_out="dollar: $tmp/home
single 'quote'
"'back`tick` $(not run) "dq" ; & | > < %0A ::error::x'"
multi
line
$tmp/home/srv/app"
  got=$(cat "$tmp/home/srv/app/out.txt" 2>/dev/null)
  if [ "$got" = "$expected_out" ]; then ok "special characters survive"; else bad "special characters survive: got [$got]"; fi
  check "remote script deleted" no_remote_script
  check "duration output" grep -q '^duration=[0-9][0-9]*$' "$tmp/gh_output"
  check "runner temp cleaned" test -z "$(ls -A "$tmp/runner")"
  if grep -v '^::add-mask::' "$tmp/out" | grep -qF "$KEY"; then bad "api key not printed"; else ok "api key not printed"; fi
  check "api key masked once" test "$(grep -c "^::add-mask::$KEY\$" "$tmp/out")" -eq 1
  if grep -rqF "$KEY" "$tmp/home" "$tmp/runner" "$tmp/log"; then bad "api key not written to disk"; else ok "api key not written to disk"; fi
  if grep -v '^::add-mask::' "$tmp/out" | grep -qF "$SSH_KEY_LINE"; then bad "ssh key not printed"; else ok "ssh key not printed"; fi
  check "ssh key lines masked" grep -qxF "::add-mask::$SSH_KEY_LINE" "$tmp/out"
  if grep -q '^::add-mask::-----' "$tmp/out"; then bad "key header lines not masked"; else ok "key header lines not masked"; fi
  if grep -rqF "$SSH_KEY_LINE" "$tmp/home" "$tmp/runner" "$tmp/log"; then bad "ssh key not written to disk"; else ok "ssh key not written to disk"; fi
  # Structural guard: a here-string or here-doc in deploy.sh could be backed by
  # a temp file and put the key on disk.
  if grep -nE '<<' "$root/scripts/deploy.sh" | grep -v '^[0-9]*:#'; then bad "no here-strings in deploy.sh"; else ok "no here-strings in deploy.sh"; fi
  agent_pid=$(head -n1 "$tmp/log.agent")
  if [ -n "$agent_pid" ] && ! kill -0 "$agent_pid" 2>/dev/null; then ok "ssh-agent stopped"; else bad "ssh-agent stopped ($agent_pid)"; fi
  # Every line the CLI prints must fall inside a stop-commands block.
  check "remote output cannot issue workflow commands" awk '
    /^::stop-commands::[0-9a-f]{32}$/ { s = 1; next }
    s && /^::[0-9a-f]{32}::$/ { s = 0; next }
    /^::warning::injected/ && !s { bad = 1 }
    END { exit bad }' "$tmp/out"

  # Content-only copy with a trailing slash, and no after-deploy run when empty.
  run_deploy "" "INPUT_SOURCE=dist/"
  check "trailing slash copies contents" test -f "$tmp/home/srv/app/index.html"
  check "no after-deploy exec when empty" test "$(grep -c '^exec ' "$tmp/log")" -eq 1

  # A failing after-deploy fails the step with its exit code and output, and
  # the uploaded script is still deleted.
  run_deploy $'echo before\nfalse\necho never' && rc=0 || rc=$?
  check "failing after-deploy exits 1" test "$rc" -eq 1
  check "failing after-deploy shows remote output" out_has '^before$'
  if out_has '^never$'; then bad "failing after-deploy stops at the error"; else ok "failing after-deploy stops at the error"; fi
  check "failing after-deploy annotation" out_has 'after-deploy failed on web-1 with exit code 1'
  check "script deleted after failure" no_remote_script
  run_deploy 'exit 42' && rc=0 || rc=$?
  check "exit code propagated" test "$rc" -eq 42
  # shellcheck disable=SC2016 # expanded on the "VM"
  run_deploy 'echo $UNSET_VARIABLE_X' && rc=0 || rc=$?
  check "after-deploy runs with -u" test "$rc" -ne 0
  run_deploy 'false | true' && rc=0 || rc=$?
  check "after-deploy runs with pipefail" test "$rc" -ne 0

  # A CLI failure stops the deploy before anything else runs.
  printf '#!/bin/sh\necho "vm not found" >&2\nexit 1\n' >"$tmp/failing"
  chmod +x "$tmp/failing"
  run_deploy 'touch ran' "RUMPTY_BIN=$tmp/failing" && rc=0 || rc=$?
  check "cli failure fails the step" test "$rc" -ne 0
  check "cli failure explained" out_has 'could not prepare target directory'
  check "cli failure shows cli output" out_has 'vm not found'

  # Empty key, and a key with a newline, are refused without printing it.
  run_deploy "" RUMPTY_API_KEY= && rc=0 || rc=$?
  check "empty api key refused" test "$rc" -ne 0
  check "empty api key explained" out_has "'api-key' is empty"
  run_deploy "" "RUMPTY_API_KEY=abc"$'\n'"secretpart" && rc=0 || rc=$?
  check "multi-line api key refused" test "$rc" -ne 0
  if out_has secretpart; then bad "multi-line api key not printed"; else ok "multi-line api key not printed"; fi

  # A pasted key with a trailing newline works and is still never printed.
  run_deploy "" "RUMPTY_API_KEY=$KEY"$'\n' && rc=0 || rc=$?
  check "trailing newline in api key accepted" test "$rc" -eq 0
  if grep -v '^::add-mask::' "$tmp/out" | grep -qF "$KEY"; then bad "trimmed api key not printed"; else ok "trimmed api key not printed"; fi

  # A connection failure on the after-deploy exec is reported as such.
  printf '#!/usr/bin/env bash\ncase "$*" in exec*" rumpty-after-deploy "*) exit 255 ;; esac\nexec "%s" "$@"\n' "$stub" >"$tmp/flaky"
  chmod +x "$tmp/flaky"
  run_deploy 'true' "RUMPTY_BIN=$tmp/flaky" && rc=0 || rc=$?
  check "connection failure exit 255" test "$rc" -eq 255
  check "connection failure explained" out_has 'the connection failed (exit 255)'

  # A missing or unusable ssh key is refused without printing it.
  run_deploy "" "INPUT_SSH_KEY=" && rc=0 || rc=$?
  check "empty ssh key refused" test "$rc" -ne 0
  check "empty ssh key explained" out_has "'ssh-key' is empty"
  run_deploy "" "INPUT_SSH_KEY=not-a-key-secretpart" && rc=0 || rc=$?
  check "invalid ssh key refused" test "$rc" -ne 0
  check "invalid ssh key explained" out_has "'ssh-key' could not be loaded"
  if grep -v '^::add-mask::' "$tmp/out" | grep -q secretpart; then bad "invalid ssh key not printed"; else ok "invalid ssh key not printed"; fi
  crlf_key=${SSH_KEY//$'\n'/$'\r\n'}$'\r\n'
  run_deploy "" "INPUT_SSH_KEY=$crlf_key" && rc=0 || rc=$?
  check "CRLF ssh key accepted" test "$rc" -eq 0

  # A target that exists as a file is refused by the remote check.
  : >"$tmp/afile"
  run_deploy "" "INPUT_TARGET=$tmp/afile" && rc=0 || rc=$?
  check "target that is a file refused" test "$rc" -ne 0
  check "target that is a file explained" out_has 'is not a directory'
fi

echo
echo "$pass passed, $failed failed"
[ "$failed" -eq 0 ]

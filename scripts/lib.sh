# shellcheck shell=bash
# Shared helpers for rumpty-deploy-action. Sourced, not executed.
#
# Every input is untrusted. Values reach these functions through environment
# variables, never through ${{ }} expressions inlined into a script.

# err prints a GitHub error annotation. It returns 0 so callers under set -e
# reach their own return/exit with the status they choose. The message is
# escaped so it cannot end the annotation or start a new workflow command.
err() {
  local msg=$1
  msg=${msg//'%'/'%25'}
  msg=${msg//$'\r'/'%0D'}
  msg=${msg//$'\n'/'%0A'}
  printf '::error title=rumpty-deploy::%s\n' "$msg" >&2
}

# trim strips leading and trailing whitespace (including CR from CRLF input).
trim() {
  local s=$1
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

# has_ctrl reports whether $1 contains a control character (newline, CR, tab, ESC, NUL is impossible in bash).
has_ctrl() {
  case $1 in
    *[[:cntrl:]]*) return 0 ;;
  esac
  return 1
}

# validate_name checks a workspace slug or VM name/id. These are passed to the
# CLI as arguments, so they must not look like flags or contain a colon (copy
# treats "a:b" as vm:path) or whitespace.
validate_name() {
  local label=$1 value=$2
  if [ -z "$value" ]; then
    err "input '$label' is required"
    return 1
  fi
  if [ "${#value}" -gt 128 ] || ! [[ $value =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
    err "input '$label' must be a name or id made of letters, digits, '.', '_' and '-' (max 128 chars)"
    return 1
  fi
}

# validate_target checks the remote directory. It must be absolute and use a
# conservative character set, because rsync/scp hand the remote path to the
# VM's shell.
validate_target() {
  local value=$1
  if [ -z "$value" ]; then
    err "input 'target' is required: an absolute directory on the VM, e.g. /srv/app"
    return 1
  fi
  if [ "${value#/}" = "$value" ]; then
    err "input 'target' must be an absolute path starting with '/', got a relative path"
    return 1
  fi
  if [ "${#value}" -gt 1024 ] || ! [[ $value =~ ^/[A-Za-z0-9._/@+=,-]*$ ]]; then
    err "input 'target' may only contain letters, digits and . _ / @ + = , - (no spaces, quotes or shell characters)"
    return 1
  fi
  case "/$value/" in
    */../* | */./*)
      err "input 'target' must not contain '.' or '..' segments"
      return 1
      ;;
  esac
  case $value in
    *//*)
      err "input 'target' must not contain empty segments ('//')"
      return 1
      ;;
    */-*)
      err "input 'target' must not have a path segment starting with '-'"
      return 1
      ;;
  esac
  if [ "$value" = "/" ]; then
    err "input 'target' must not be '/'"
    return 1
  fi
}

# MIN_CLI_VERSION is the oldest CLI this action is written against: it quotes
# each argument of a multi-argument `rumpty exec` command.
MIN_CLI_VERSION=1.5.0

# validate_cli_version accepts X.Y.Z or vX.Y.Z (>= MIN_CLI_VERSION) and prints X.Y.Z.
validate_cli_version() {
  local v=${1#v} a b c ma mb mc
  if ! [[ $v =~ ^[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,4}$ ]]; then
    err "input 'cli-version' must look like 1.5.0"
    return 1
  fi
  IFS=. read -r a b c <<<"$v"
  IFS=. read -r ma mb mc <<<"$MIN_CLI_VERSION"
  if ((10#$a < ma || (10#$a == ma && (10#$b < mb || (10#$b == mb && 10#$c < mc))))); then
    err "input 'cli-version' must be $MIN_CLI_VERSION or newer"
    return 1
  fi
  printf '%s' "$v"
}

# parse_sources reads newline-separated paths from $1 and fills the global
# array SOURCES. Blank lines are skipped and surrounding whitespace trimmed.
# Each path must exist locally. Paths are relative to the current directory
# (the workspace) or absolute.
parse_sources() {
  local raw=$1 line
  SOURCES=()
  while IFS= read -r line || [ -n "$line" ]; do
    line=$(trim "$line")
    [ -z "$line" ] && continue
    if has_ctrl "$line"; then
      err "input 'source' contains a control character"
      return 1
    fi
    case $line in
      -*)
        err "source '$line' must not start with '-'; write ./$line"
        return 1
        ;;
      *:*)
        err "source '$line' must not contain ':' (the CLI reads 'a:b' as vm:path)"
        return 1
        ;;
    esac
    if [ "$line" = "/" ]; then
      err "source '/' is not allowed; name the files or directories to upload"
      return 1
    fi
    if [ ! -e "$line" ]; then
      err "source '$line' does not exist (paths are relative to $(pwd))"
      return 1
    fi
    if [ -d "$line" ] && [ -e "$line/.git" ]; then
      printf '::warning title=rumpty-deploy::source %s contains .git, which will be uploaded too (it can hold the checkout token unless actions/checkout uses persist-credentials: false)\n' "${line//'%'/'%25'}" >&2
    fi
    SOURCES+=("$line")
  done <<<"$raw"
  if [ "${#SOURCES[@]}" -eq 0 ]; then
    err "input 'source' is required: one or more paths, one per line"
    return 1
  fi
}

# validate_inputs checks every input from the environment and, on success,
# leaves the normalised values in globals: VM, WS, TARGET, SOURCES, CLI_VERSION.
validate_inputs() {
  VM=$(trim "${INPUT_VM-}")
  WS=$(trim "${INPUT_WORKSPACE-}")
  TARGET=$(trim "${INPUT_TARGET-}")
  # Normalise a trailing slash so "$TARGET/" is well formed.
  while [ "${#TARGET}" -gt 1 ] && [ "${TARGET%/}" != "$TARGET" ]; do TARGET=${TARGET%/}; done

  validate_name workspace "$WS" || return 1
  validate_name vm "$VM" || return 1
  validate_target "$TARGET" || return 1
  parse_sources "${INPUT_SOURCE-}" || return 1
  # shellcheck disable=SC2034 # read by callers
  CLI_VERSION=$(validate_cli_version "$(trim "${INPUT_CLI_VERSION:-1.5.0}")") || return 1
  if [ "${HAS_API_KEY-}" != "true" ] && [ -z "${RUMPTY_API_KEY-}" ]; then
    err "input 'api-key' is required: pass it from a secret, e.g. api-key: \${{ secrets.RUMPTY_API_KEY }}"
    return 1
  fi
  if [ "${HAS_SSH_KEY-}" != "true" ] && [ -z "${INPUT_SSH_KEY-}" ]; then
    err "input 'ssh-key' is required: a private key whose public key is on the VM, from a secret, e.g. ssh-key: \${{ secrets.RUMPTY_SSH_KEY }}"
    return 1
  fi
}

# sha256_of prints the SHA-256 of file $1.
sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum -- "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 -- "$1" | awk '{print $1}'
  else
    err "need sha256sum or shasum to verify the CLI download"
    return 1
  fi
}

# expected_sha prints the checksum listed for archive name $2 in checksums
# file $1, or fails if there is no single well-formed entry.
expected_sha() {
  local file=$1 name=$2 sum
  sum=$(awk -v f="$name" '$2 == f || $2 == "*" f { print $1 }' "$file")
  if ! [[ $sum =~ ^[0-9a-f]{64}$ ]]; then
    err "no valid checksum for $name"
    return 1
  fi
  printf '%s' "$sum"
}

# verify_sha checks file $1 against expected hex digest $2.
verify_sha() {
  local file=$1 want=$2 got
  got=$(sha256_of "$file") || return 1
  if [ "$got" != "$want" ]; then
    err "checksum mismatch for $(basename -- "$file"): expected $want, got $got. Refusing to run it."
    return 1
  fi
}

# random_hex prints 32 random hex characters.
random_hex() {
  od -An -N16 -tx1 /dev/urandom | tr -d ' \n'
}

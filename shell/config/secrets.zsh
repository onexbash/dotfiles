# -- SECRETS -- #

# Watch the Proton Pass Auth URL & open it in the Browser
_pass_login_watch() {
  local line url opened=0
  while IFS= read -r line || [[ -n $line ]]; do
    printf '%s\n' "$line" # pass pass-cli's own output through unchanged
    if ((!opened)) && [[ ${PASS_OPEN_BROWSER:-1} == 1 && $line == *https://account.proton.me/* ]]; then
      url="https://account.proton.me/${line#*https://account.proton.me/}"
      url=${url%%[[:space:]]*}
      _open_url "$url" >/dev/null 2>&1 && opened=1 && log_info "Opened the login page in your default browser."
    fi
  done
}

# Ensure Proton Pass CLI is authenticated (arguments are passed to `pass-cli login`)
_pass_auth() {
  if ! command -v pass-cli >/dev/null 2>&1; then
    log_err "pass-cli not found in PATH. Install it from https://proton.me/pass/download"
    return 127
  fi
  # `pass-cli info` exits non-zero when there is no valid session
  if pass-cli info >/dev/null 2>&1; then
    log_ok "Proton Pass CLI is authenticated."
    return 0
  fi
  log_warn "Proton Pass CLI is not authenticated."
  log_info "Running: pass-cli login${*:+ $*}"
  # Process substitution keeps pass-cli's exit status (works in bash and zsh)
  if ! pass-cli login "$@" > >(_pass_login_watch) 2>&1; then
    log_err "pass-cli login failed."
    return 1
  fi
  # Verify the new session actually works
  if pass-cli info >/dev/null 2>&1; then
    log_ok "Logged in to Proton Pass."
  else
    log_err "Login finished, but the session could not be verified (pass-cli info still fails)."
    return 1
  fi
}

# Print the value of a pass:// reference
_pass_read() {
  pass-cli item view "$1"
}

# ---- KeePassXC helpers ---- #
# keepassxc-cli has no session: the master password of the unlocked vault is kept in the
# non-exported shell variable _KPXC_PW (child processes don't see it) until vault_lock.

# Run keepassxc-cli (not on PATH by default on macOS: fall back to the app bundle)
_kpxc_cli() {
  if command -v keepassxc-cli >/dev/null 2>&1; then
    keepassxc-cli "$@"
  elif [[ -x /Applications/KeePassXC.app/Contents/MacOS/keepassxc-cli ]]; then
    /Applications/KeePassXC.app/Contents/MacOS/keepassxc-cli "$@"
  else
    return 127
  fi
}

# Run keepassxc-cli <command> [options] <db> [args] with the cached master password & key file
_kpxc_run() {
  local cmd=$1 db=$2
  shift 2
  local -a opts=(-q)
  if [[ -n ${KPXC_KEY_FILE-} ]]; then opts+=(-k "$KPXC_KEY_FILE"); fi
  printf '%s\n' "${_KPXC_PW-}" | _kpxc_cli "$cmd" "${opts[@]}" "$db" "$@"
}

# Unlock a vault: ask for the master password (3 tries) & keep it for this shell
_kpxc_unlock() {
  local vault=$1 db pw tries=0
  db="$KPXC_VAULT_DIR/$vault.kdbx"

  if [[ -z $vault ]]; then
    log_err "No KeePassXC vault given (usage: vault_auth kpxc <Vault>)."
    return 2
  fi
  if [[ ${_KPXC_VAULT-} == "$vault" ]]; then
    log_ok "KeePassXC vault '$vault' is unlocked."
    return 0
  fi
  if ! _kpxc_cli --version >/dev/null 2>&1; then
    log_err "keepassxc-cli not found. Install KeePassXC from https://keepassxc.org/download"
    return 127
  fi
  if [[ ! -f $db ]]; then
    log_err "KeePassXC vault not found: $db"
    return 1
  fi
  if ! { : </dev/tty; } 2>/dev/null; then
    log_err "No terminal available to ask for the master password of '$vault'."
    return 1
  fi

  vault_lock # only one vault is kept unlocked at a time
  while ((tries < 3)); do
    printf 'KeePassXC master password for "%s": ' "$vault" >&2
    IFS= read -rs pw </dev/tty || break
    printf '\n' >&2
    _KPXC_PW=$pw
    if _kpxc_run db-info "$db" >/dev/null 2>&1; then
      _KPXC_VAULT=$vault
      log_ok "Unlocked KeePassXC vault '$vault'."
      return 0
    fi
    vault_lock
    log_err "Could not unlock '$vault' (wrong password or key file)."
    tries=$((tries + 1))
  done
  return 1
}

# Print the value of a kpxc:// reference (unlocks its vault if needed)
_kpxc_read() {
  local ref=$1 rest vault entry attr
  rest=${ref#kpxc://}
  if [[ $rest != */*/* ]]; then
    log_err "Invalid reference: $ref (expected kpxc://<Vault>/<Group>/<Entry>/<Attribute>)"
    return 2
  fi
  vault=${rest%%/*} # <Vault>
  rest=${rest#*/}   # <Group>/.../<Entry>/<Attribute>
  entry=${rest%/*}  # <Group>/.../<Entry>
  attr=${rest##*/}  # <Attribute>

  _kpxc_unlock "$vault" >/dev/null || return
  _kpxc_run show "$KPXC_VAULT_DIR/$vault.kdbx" -s -a "$attr" "$entry"
}

# ---- Shared helpers ---- #

# Print the source a reference belongs to: "pass" or "kpxc://<Vault>" (empty if it's no reference)
_vault_source() {
  local rest
  case $1 in
    pass://*) printf 'pass\n' ;;
    kpxc://*) rest=${1#kpxc://}; printf 'kpxc://%s\n' "${rest%%/*}" ;;
  esac
}

# Print the value of a reference (Proton Pass or KeePassXC)
_vault_read() {
  case $1 in
    pass://*) _pass_read "$1" ;;
    kpxc://*) _kpxc_read "$1" ;;
    *) log_err "Unknown reference type: $1"; return 2 ;;
  esac
}

# ---- Main functions ---- #

# Log in to Proton Pass or unlock a KeePassXC vault
#   vault_auth                        -> Proton Pass
#   vault_auth pass [login args]      -> Proton Pass (args are passed to `pass-cli login`)
#   vault_auth kpxc "Team Digital"    -> KeePassXC vault $KPXC_VAULT_DIR/Team Digital.kdbx
#   vault_auth <pass://… | kpxc://…>  -> whatever the reference points to
vault_auth() {
  local rest
  [[ -n ${I_OK-} ]] || tty_styles
  case ${1-} in
    kpxc | keepassxc) _kpxc_unlock "${2-}" ;;
    kpxc://*) rest=${1#kpxc://}; _kpxc_unlock "${rest%%/*}" ;;
    pass | proton) shift; _pass_auth "$@" ;;
    pass://*) _pass_auth ;;
    *) _pass_auth "$@" ;;
  esac
}

# Forget the master password of the unlocked KeePassXC vault
vault_lock() {
  unset _KPXC_VAULT _KPXC_PW
}

# Read the references in secrets.env (Proton Pass & KeePassXC) & export their values
vault_env() {
  local file=${1:-$HOME/.config/shell/secrets.env} key ref src value last="" auth_ok=0 failed=0
  local was_unlocked=${_KPXC_VAULT-}

  [[ -n ${I_OK-} ]] || tty_styles
  read_env "$file" || return

  # Grouped by source (Proton Pass / each KeePassXC vault), so each one is authenticated once.
  # Read on fd 3 so pass-cli login & password prompts keep the terminal on stdin.
  while IFS=$'\t' read -r -u 3 src key; do
    ref=$(printenv "$key")

    if [[ $src != "$last" ]]; then
      last=$src
      if vault_auth "$src"; then auth_ok=1; else auth_ok=0; fi
    fi

    if ((auth_ok)) && value=$(_vault_read "$ref") && [[ -n $value ]]; then
      export "$key=$value"
    else
      unset "$key" # don't leave the reference behind as the "secret"
      log_err "Could not read $key ($ref)"
      failed=1
    fi
  done 3< <(
    sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p' "$file" | while IFS= read -r key; do
      src=$(_vault_source "$(printenv "$key")")
      [[ -n $src ]] && printf '%s\t%s\n' "$src" "$key"
    done | sort -t $'\t' -k1,1 -s
  )

  # Lock KeePassXC again, unless it was already unlocked before (vault_auth called manually)
  [[ -n $was_unlocked ]] || vault_lock

  ((failed)) && return 1
  log_ok "Secrets exported."
}

# Load the SSH keys of a Proton Pass vault into the ssh-agent (default: $PASS_SSH_VAULT)
vault_ssh() {
  local vault=${1:-$PASS_SSH_VAULT}

  vault_auth pass || return

  # ssh-add -l exits with 2 if no agent is reachable (0 = has keys, 1 = no keys)
  ssh-add -l >/dev/null 2>&1
  if (($? == 2)); then
    log_err "Cannot connect to the ssh-agent (SSH_AUTH_SOCK='${SSH_AUTH_SOCK-}')."
    return 1
  fi

  pass-cli ssh-agent load --vault-name "$vault" || {
    log_err "Loading SSH keys from vault '$vault' failed."
    return 1
  }
}

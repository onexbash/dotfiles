# -- SECRETS -- #
# Proton Pass & KeePassXC references -> environment variables (sourced by ~/.zshrc; works in zsh & bash)
#
# References (in secrets.env):
#   Proton Pass: pass://<Vault>/<Item>/<Field>
#   KeePassXC:   kpxc://<personal|cratos>/<Group>/.../<Entry>/<Attribute>
#                (personal = $XVAULT_KPXC, cratos = $XVAULT_KPXC_CRATOS)
#
#   vault_auth                          Log in to Proton Pass & unlock all KeePassXC vaults
#   vault_auth pass [login args]        Log in to Proton Pass
#   vault_auth kpxc [personal|cratos]   Unlock a KeePassXC vault (default: personal)
#   vault_env  [file]                   Export the secrets referenced in $SHELL_CONFIG_DIR/secrets.env
#   vault_ssh  [vault]                  Load the SSH keys of a Proton Pass vault (default: $XVAULT_PROTON_SSH)
#   vault_lock                          Forget the KeePassXC master passwords
#
# Optional: KPXC_KEY_FILE=<file> is used in addition to the master password.

# keepassxc-cli is not on PATH by default on macOS: fall back to the app bundle
KPXC_CLI=$(command -v keepassxc-cli 2>/dev/null) || KPXC_CLI=/Applications/KeePassXC.app/Contents/MacOS/keepassxc-cli

# ---- Proton Pass ---- #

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
  pass-cli info >/dev/null 2>&1 && return 0 # exits non-zero without a valid session

  log_warn "Proton Pass CLI is not authenticated."
  log_info "Running: pass-cli login${*:+ $*}"
  # Process substitution keeps pass-cli's exit status
  if ! pass-cli login "$@" > >(_pass_login_watch) 2>&1; then
    log_err "pass-cli login failed."
    return 1
  fi
  if ! pass-cli info >/dev/null 2>&1; then
    log_err "Login finished, but the session could not be verified (pass-cli info still fails)."
    return 1
  fi
}

# Print the value of pass://<Vault>/<Item>/<Field>
# Looked up by name with options: pass-cli's own URI parser rejects titles like "[GitHub] PAT - Public.Read"
_pass_read() {
  local rest=${1#pass://} item
  if [[ $rest != ?*/?*/?* ]]; then
    log_err "Invalid reference: $1 (expected pass://<Vault>/<Item>/<Field>)"
    return 2
  fi
  item=${rest#*/}
  pass-cli item view --vault-name "${rest%%/*}" --item-title "${item%/*}" --field "${item##*/}"
}

# ---- KeePassXC ---- #
# keepassxc-cli has no session: a vault's master password is kept in the non-exported shell
# variable _KPXC_PW_<vault> (child processes don't see it) until vault_lock.

# Set `db` (vault file) & `pw_var` (variable holding its master password) in the calling function
# Adding a vault: also add its name to vault_auth & vault_lock
_kpxc_vault() {
  case $1 in
    personal) db=$XVAULT_KPXC ;;
    cratos) db=$XVAULT_KPXC_CRATOS ;;
    *) log_err "Unknown KeePassXC vault: '$1' (use: personal | cratos)"; return 2 ;;
  esac
  pw_var=_KPXC_PW_$1
}

# keepassxc-cli <command> <vault> [args], with the vault's cached master password & key file
_kpxc() {
  [[ -n ${ZSH_VERSION-} ]] && setopt localoptions noxtrace || { local - 2>/dev/null; set +x; } # keep secrets out of `set -x`
  local cmd=$1 db pw_var pw
  _kpxc_vault "$2" || return
  shift 2
  eval "pw=\${$pw_var-}"
  local -a opts=(-q)
  [[ -n ${KPXC_KEY_FILE-} ]] && opts+=(-k "$KPXC_KEY_FILE")
  printf '%s\n' "$pw" | "$KPXC_CLI" "$cmd" "${opts[@]}" "$db" "$@"
}

# Unlock a vault: ask for its master password (3 tries) & keep it for this shell
_kpxc_unlock() {
  [[ -n ${ZSH_VERSION-} ]] && setopt localoptions noxtrace || { local - 2>/dev/null; set +x; }
  local name=${1:-personal} db pw_var pw try
  _kpxc_vault "$name" || return
  eval "pw=\${$pw_var-}"
  [[ -n $pw ]] && return 0 # already unlocked

  if [[ ! -x $KPXC_CLI ]]; then
    log_err "keepassxc-cli not found. Install KeePassXC from https://keepassxc.org/download"
    return 127
  fi
  if [[ ! -f $db ]]; then
    log_err "KeePassXC vault '$name' not found: '$db'"
    return 1
  fi
  if ! { : </dev/tty; } 2>/dev/null; then
    log_err "No terminal available to ask for the master password of '$name'."
    return 1
  fi

  for try in 1 2 3; do
    printf 'KeePassXC master password for "%s": ' "$name" >&2
    IFS= read -rs pw </dev/tty || break
    printf '\n' >&2
    eval "$pw_var=\$pw"
    _kpxc db-info "$name" >/dev/null 2>&1 && return 0
    unset "$pw_var"
    log_err "Could not unlock '$name' (wrong password or key file)."
  done
  return 1
}

# Print the value of kpxc://<vault>/<Group>/.../<Entry>/<Attribute>
_kpxc_read() {
  local rest=${1#kpxc://} name
  name=${rest%%/*}
  rest=${rest#*/}
  if [[ $rest != ?*/?* ]]; then
    log_err "Invalid reference: $1 (expected kpxc://<vault>/<Group>/<Entry>/<Attribute>)"
    return 2
  fi
  _kpxc show "$name" -s -a "${rest##*/}" "${rest%/*}" # <Attribute> of <Group>/.../<Entry>
}

# Print the value of a pass:// or kpxc:// reference
_vault_read() {
  case $1 in
    pass://*) _pass_read "$1" ;;
    kpxc://*) _kpxc_read "$1" ;;
  esac
}

# ---- Main functions ---- #

# Log in to Proton Pass and/or unlock KeePassXC vaults
vault_auth() {
  local name failed=0
  [[ -n ${I_OK-} ]] || tty_styles
  case ${1-} in
    '') # everything: Proton Pass & all KeePassXC vaults (keeps going if one fails)
      vault_auth pass || failed=1
      for name in personal cratos; do vault_auth kpxc "$name" || failed=1; done
      return $failed ;;
    pass | proton)
      shift
      _pass_auth "$@" && log_ok "Proton Pass CLI is authenticated." ;;
    kpxc | keepassxc)
      _kpxc_unlock "${2:-personal}" && log_ok "KeePassXC vault '${2:-personal}' is unlocked." ;;
    *) log_err "Unknown vault type: $1 (use: pass | kpxc)"; return 2 ;;
  esac
}

# Forget the KeePassXC master passwords
vault_lock() {
  unset _KPXC_PW_personal _KPXC_PW_cratos
}

# Read the references in secrets.env, decrypt them & export the values
vault_env() {
  [[ -n ${ZSH_VERSION-} ]] && setopt localoptions noxtrace || { local - 2>/dev/null; set +x; }
  local file=${1:-$SHELL_CONFIG_DIR/secrets.env} key ref src value seen="" denied="" failed=0

  [[ -n ${I_OK-} ]] || tty_styles
  read_env "$file" || return

  # Variable names defined in the file (read on fd 3, so logins & password prompts keep the terminal)
  while IFS= read -r -u 3 key; do
    ref=$(printenv "$key")
    case $ref in
      pass://*) src=pass ;;
      kpxc://*) src=${ref#kpxc://} src=${src%%/*} ;;
      *) continue ;; # plain value, no reference
    esac

    # Authenticate each vault once, on its first reference (not inside $(…), so the unlock is kept)
    if [[ " $seen " != *" $src "* ]]; then
      seen+=" $src"
      case $src in pass) _pass_auth ;; *) _kpxc_unlock "$src" ;; esac || denied+=" $src"
    fi

    if [[ " $denied " != *" $src "* ]] && value=$(_vault_read "$ref") && [[ -n $value ]]; then
      export "$key=$value"
    else
      unset "$key" # don't leave the reference behind as the "secret"
      log_err "Could not read $key ($ref)"
      failed=1
    fi
  done 3< <(sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p' "$file")

  vault_lock # the values are exported, the master passwords aren't needed anymore
  ((failed)) && return 1
  log_ok "Secrets exported."
}

# Load the SSH keys of a Proton Pass vault into the ssh-agent
vault_ssh() {
  local vault=${1:-$XVAULT_PROTON_SSH}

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

# -- SECRETS -- #
# Proton Pass & KeePassXC references -> environment variables (sourced by ~/.zshrc; works in zsh & bash)
#
# References (in secrets.env):
#   Proton Pass: pass://<Vault>/<Item>/<Field>
#   KeePassXC:   kpxc://<personal|cratos>/<Group>/.../<Entry>/<Attribute>
#                (personal = $XVAULT_KPXC, cratos = $XVAULT_KPXC_CRATOS)
#
#   vault_auth [--secrets file|prompt]                     Log in to Proton Pass & unlock all KeePassXC vaults
#   vault_auth [--secrets file|prompt] pass [login args]   Log in to Proton Pass
#   vault_auth [--secrets file|prompt] kpxc [personal|cratos]   Unlock a KeePassXC vault (default: personal)
#   vault_env  [file]       Export the secrets referenced in $SHELL_CONFIG_DIR/secrets.env
#   vault_ssh  [vault]      Load the SSH keys of a Proton Pass vault (default: $XVAULT_PROTON_SSH)
#   vault_lock              Forget the KeePassXC master passwords
#
# Vault secrets ($VAULT_SECRETS_FILE, default: $XDG_CONFIG_HOME/shell/.env.secrets):
#   VAULT_SECRET_PROTON        Proton Pass personal access token (pst_…) or extra password
#   VAULT_SECRET_KPXC          KeePassXC master password of $XVAULT_KPXC
#   VAULT_SECRET_KPXC_CRATOS   KeePassXC master password of $XVAULT_KPXC_CRATOS
#   --secrets file (default): use the values that are set, prompt for the missing ones
#   --secrets prompt:         ignore the file, always prompt (Proton Pass: browser login)
#   The file is only read, never sourced: the values don't end up in your shell's variables.
#
# Optional: KPXC_KEY_FILE=<file> is used in addition to the master password.

: "${VAULT_SECRETS_FILE:=${XDG_CONFIG_HOME:-$HOME/.config}/shell/.env.secrets}"

# keepassxc-cli is not on PATH by default on macOS: fall back to the app bundle
KPXC_CLI=$(command -v keepassxc-cli 2>/dev/null) || KPXC_CLI=/Applications/KeePassXC.app/Contents/MacOS/keepassxc-cli

# ---- Vault secrets ---- #

# Print a variable's value from the secrets file (KEY=value, KEY='value' or KEY="value")
# Fails if the file or the variable is missing, or `vault_auth --secrets prompt` is running.
# _vault_secrets_mode is set by vault_auth: auto (default) | file | prompt
_vault_secret() {
  [[ -n ${ZSH_VERSION-} ]] && setopt localoptions noxtrace || { local - 2>/dev/null; set +x; } # keep secrets out of `set -x`
  local key=$1 mode=${_vault_secrets_mode:-auto} line value

  [[ $mode == prompt ]] && return 1
  if [[ ! -r $VAULT_SECRETS_FILE ]]; then
    [[ $mode == file ]] && log_warn "Secrets file not found: $VAULT_SECRETS_FILE (prompting instead)"
    return 1
  fi

  while IFS= read -r line || [[ -n $line ]]; do
    line=${line#export }
    [[ $line == "$key="* ]] || continue
    value=${line#*=}
    case $value in \'*\' | \"*\") value=${value:1:${#value}-2} ;; esac # strip the quotes
  done <"$VAULT_SECRETS_FILE"

  if [[ -z $value ]]; then
    [[ $mode == file ]] && log_warn "$key is not set in $VAULT_SECRETS_FILE (prompting instead)"
    return 1
  fi
  printf '%s' "$value"
}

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
# VAULT_SECRET_PROTON: a personal access token (pst_…) logs in without the browser,
# any other value is used as the extra password of the browser login.
_pass_auth() {
  [[ -n ${ZSH_VERSION-} ]] && setopt localoptions noxtrace || { local - 2>/dev/null; set +x; }
  local secret
  if ! command -v pass-cli >/dev/null 2>&1; then
    log_err "pass-cli not found in PATH. Install it from https://proton.me/pass/download"
    return 127
  fi
  pass-cli info >/dev/null 2>&1 && return 0 # exits non-zero without a valid session

  log_warn "Proton Pass CLI is not authenticated."
  secret=$(_vault_secret VAULT_SECRET_PROTON)
  if [[ $secret == pst_* ]]; then
    log_info "Running: pass-cli login (personal access token from $VAULT_SECRETS_FILE)"
    if ! PROTON_PASS_PERSONAL_ACCESS_TOKEN=$secret pass-cli login "$@"; then
      log_err "pass-cli login with the personal access token failed."
      return 1
    fi
  else
    log_info "Running: pass-cli login${*:+ $*}"
    local -a extra=() # extra password only if one is set (an empty one would count as wrong)
    [[ -n $secret ]] && extra=("PROTON_PASS_EXTRA_PASSWORD=$secret")
    # Process substitution keeps pass-cli's exit status
    if ! env "${extra[@]}" pass-cli login "$@" > >(_pass_login_watch) 2>&1; then
      log_err "pass-cli login failed."
      return 1
    fi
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

# Set `db` (vault file), `secret_key` (its variable in the secrets file) & `pw_var` (variable
# holding the unlocked master password) in the calling function
# Adding a vault: also add its name to vault_auth & vault_lock
_kpxc_vault() {
  case $1 in
    personal) db=$XVAULT_KPXC secret_key=VAULT_SECRET_KPXC ;;
    cratos) db=$XVAULT_KPXC_CRATOS secret_key=VAULT_SECRET_KPXC_CRATOS ;;
    *) log_err "Unknown KeePassXC vault: '$1' (use: personal | cratos)"; return 2 ;;
  esac
  pw_var=_KPXC_PW_$1
}

# keepassxc-cli <command> <vault> [args], with the vault's cached master password & key file
_kpxc() {
  [[ -n ${ZSH_VERSION-} ]] && setopt localoptions noxtrace || { local - 2>/dev/null; set +x; }
  local cmd=$1 db secret_key pw_var pw
  _kpxc_vault "$2" || return
  shift 2
  eval "pw=\${$pw_var-}"
  local -a opts=(-q)
  [[ -n ${KPXC_KEY_FILE-} ]] && opts+=(-k "$KPXC_KEY_FILE")
  printf '%s\n' "$pw" | "$KPXC_CLI" "$cmd" "${opts[@]}" "$db" "$@"
}

# Unlock a vault with its master password from the secrets file or a prompt (3 tries)
_kpxc_unlock() {
  [[ -n ${ZSH_VERSION-} ]] && setopt localoptions noxtrace || { local - 2>/dev/null; set +x; }
  local name=${1:-personal} db secret_key pw_var pw try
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

  # From the secrets file
  if pw=$(_vault_secret "$secret_key"); then
    eval "$pw_var=\$pw"
    _kpxc db-info "$name" >/dev/null 2>&1 && return 0
    unset "$pw_var"
    log_warn "$secret_key in $VAULT_SECRETS_FILE is wrong (prompting instead)."
  fi

  # Prompt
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

# Log in to Proton Pass and/or unlock KeePassXC vaults (see the top of this file)
vault_auth() {
  local _vault_secrets_mode=auto name failed=0
  local -a args=()
  [[ -n ${I_OK-} ]] || tty_styles

  # --secrets file|prompt (or --secrets=…), anywhere in the arguments
  while (($#)); do
    case $1 in
      --secrets=*) _vault_secrets_mode=${1#*=} ;;
      --secrets) _vault_secrets_mode=${2-}; (($# > 1)) && shift ;;
      *) args+=("$1") ;;
    esac
    shift
  done
  set -- "${args[@]}"
  case $_vault_secrets_mode in
    auto | file | prompt) ;;
    *) log_err "Unknown --secrets value: '$_vault_secrets_mode' (use: file | prompt)"; return 2 ;;
  esac

  case ${1-} in
    '') # everything: Proton Pass & all KeePassXC vaults (keeps going if one fails)
      _pass_auth && log_ok "Proton Pass CLI is authenticated." || failed=1
      for name in personal cratos; do
        _kpxc_unlock "$name" && log_ok "KeePassXC vault '$name' is unlocked." || failed=1
      done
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

#!/usr/bin/env bash
# =============================================================================
# prefer-builtin-tools.sh — Claude Code PreToolUse hook (matcher: "Bash")
#
# Denies Bash commands that only duplicate a built-in tool and tells Claude
# which tool to use instead:
#   grep/egrep/fgrep/rg/ag/ack on files               -> Grep
#   find/fd with plain name/path matching             -> Glob
#   cat/head/tail/nl/bat/sed/awk just to view a file  -> Read (or Grep)
#   sed -i, perl -i, awk -i inplace                   -> Edit
#   echo/printf > file, cat > file <<EOF, echo | tee  -> Write / Edit
#
# Left alone (no built-in equivalent):
#   - filters on command OUTPUT:  npm test 2>&1 | grep FAIL,  git log | head
#   - a file read feeding real processing:  awk … f | sort | uniq -c,  cat f | jq
#   - tail -f/-F,  cat a b > c (copy/concat),  cmd > out.log
#   - find/fd with predicates Glob lacks (-mtime, -size, -type d, -delete, -exec rm)
#     or feeding real processing (find … | xargs rm,  find … | wc -l)
#   - everything else (git, go, pnpm, podman, …)
#
# Fallback: if the built-in tool genuinely can't do it, Claude re-runs the
# command with a trailing comment   # bash-fallback: <reason>
#   - read/search commands   -> normal permission flow (your allow rules apply)
#   - file-changing commands -> always asks you, even if an allow rule matches
#
# Heuristic, not a shell parser. Requires jq; fails open without it.
# Compatible with bash 3.2 (macOS /bin/bash).
# =============================================================================

command -v jq >/dev/null 2>&1 || exit 0

input=$(cat)
cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null) || exit 0
[ -z "$cmd" ] && exit 0

FALLBACK=0
if printf '%s' "$cmd" | grep -Eq '#[[:space:]]*bash-fallback:[[:space:]]*[^[:space:]]{3,}'; then
  FALLBACK=1
fi
HINT=" If the built-in tool genuinely cannot do this, re-run the same command with a trailing comment '# bash-fallback: <why the built-in tool is insufficient>'."

emit() {   # $1 = deny|ask, $2 = reason
  jq -n --arg d "$1" --arg r "$2" '{
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: $d,
      permissionDecisionReason: $r
    }
  }'
  exit 0
}

# block KIND MESSAGE   (KIND: "read" = read/search, "write" = changes files)
block() {
  [ $FALLBACK -eq 0 ] && emit deny "Blocked: $2$HINT"
  [ "$1" = write ] && emit ask "Bash fallback that changes files instead of using Edit/Write. Please confirm."
  return 0   # justified read-only fallback: keep scanning, normal permission flow
}

# --- Normalise the command ----------------------------------------------------
norm=$cmd
# Heredoc bodies are data, not commands: only analyse the first line.
case $norm in *'<<'*) norm=${norm%%$'\n'*} ;; esac

norm=$(printf '%s\n' "$norm" | sed -E \
  -e "s/'[^']*'/Q/g" \
  -e 's/"([^"\\]|\\.)*"/Q/g' \
  -e 's/\\[()]//g' \
  -e 's/(^|[[:space:]])#.*$//' \
  -e 's/[0-9]*>&[0-9-]+//g' \
  -e 's/&>>?/>/g' \
  -e 's/\|&/|/g' \
  -e 's/\$\(|`|\(|\)/;/g' \
  -e 's/&&|\|\||&/;/g')
norm=$(printf '%s' "$norm" | tr '\n' ';')
# Now: quoted strings -> Q, chains separated by ';', pipeline stages by '|'.

# --- Helpers ------------------------------------------------------------------
VIEWERS=" cat head tail less more nl bat grep egrep fgrep rg ag ack sed gsed "
is_viewer()    { case $VIEWERS in *" $1 "*) return 0 ;; esac; return 1; }
# A file reader whose output goes nowhere or only into another viewer.
just_viewing() { [ -z "$1" ] || is_viewer "$1"; }

# parse_stage TEXT -> sets NAME and ARGS (wrappers and VAR=value stripped)
parse_stage() {
  local w j=0 t
  read -ra w <<<"$1"
  NAME=""; ARGS=()
  while [ $j -lt ${#w[@]} ]; do
    t=${w[$j]}
    if [[ $t =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then j=$((j + 1)); continue; fi
    case $t in
      sudo|command|builtin|exec|nohup|time|nice|env|noglob|timeout|stdbuf)
        j=$((j + 1))
        while [ $j -lt ${#w[@]} ]; do   # wrapper options / durations
          case ${w[$j]} in
            -*) j=$((j + 1)) ;;
            *) if [[ ${w[$j]} =~ ^[0-9.]+[smhd]?$ ]]; then j=$((j + 1)); else break; fi ;;
          esac
        done ;;
      *) break ;;
    esac
  done
  [ $j -lt ${#w[@]} ] || return 0
  NAME=${w[$j]}; NAME=${NAME##*/}; NAME=${NAME#\\}
  ARGS=("${w[@]:$((j + 1))}")
}

writes_file() {   # redirect to a file other than /dev/null?
  local t next=0
  for t in "$@"; do
    if [ $next -eq 1 ]; then [ "$t" != /dev/null ] && return 0; next=0; continue; fi
    case $t in
      '>'|'>>') next=1 ;;
      '>>'*) [ "${t#>>}" != /dev/null ] && return 0 ;;
      '>'*)  [ "${t#>}"  != /dev/null ] && return 0 ;;
    esac
  done
  return 1
}

count_files() {   # non-option, non-redirect arguments
  local t n=0 skip=0
  for t in "$@"; do
    if [ $skip -eq 1 ]; then skip=0; continue; fi
    case $t in
      '>'|'>>'|'<') skip=1 ;;
      -*|'>'*|'<'*) ;;
      *) n=$((n + 1)) ;;
    esac
  done
  echo $n
}

has_inplace_flag() {   # sed -i / -i.bak / -Ei / --in-place, perl -pi
  local t
  for t in "$@"; do
    case $t in --in-place*) return 0 ;; esac
    [[ $t =~ ^-[A-Za-z]*i ]] && return 0
  done
  return 1
}

check_delegated() {   # commands run via find -exec / fd -x / xargs
  local t
  for t in "$@"; do
    case ${t##*/} in
      grep|egrep|fgrep|rg|ag|ack)
        block read "'${t##*/}' run via find/xargs: use the Grep tool (it searches recursively; restrict files with its glob/type parameters)." ;;
      cat|head|tail|nl|bat)
        block read "'${t##*/}' run via find/xargs: use Glob to find the files, then the Read tool." ;;
      sed|gsed|perl)
        has_inplace_flag "$@" && block write "'${t##*/} -i' run via find/xargs: use Grep/Glob to find the files, then the Edit tool (replace_all: true for every occurrence)." ;;
    esac
  done
}

find_is_advanced() {   # predicates Glob can't express
  local t prev=""
  for t in "$@"; do
    case $t in
      -mtime|-mmin|-atime|-amin|-ctime|-cmin|-newer*|-size|-perm|-user|-group|\
      -empty|-delete|-exec|-execdir|-ok|-okdir|-printf|-fprint*|-links|-inum|\
      -samefile|-prune|--changed-within|--changed-before|--size|-S|--owner|\
      --exec|-x|--exec-batch|-X) return 0 ;;
    esac
    case $prev in
      -type|-t|--type) case $t in f|file) ;; *) return 0 ;; esac ;;
    esac
    prev=$t
  done
  return 1
}

awk_has_file_args() {
  local t skip=0 prog=0 files=0
  for t in "$@"; do
    if [ $skip -eq 1 ]; then skip=0; continue; fi
    case $t in
      -F|-v|-f|-i) skip=1; continue ;;
      -*|'>'*|'<'*) continue ;;
    esac
    if [ $prog -eq 0 ]; then prog=1; continue; fi
    [[ $t =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] && continue
    files=$((files + 1))
  done
  [ $files -gt 0 ]
}

# --- Analyse one stage: $1 = position, $2 = first stage's name, $3 = next stage's name
analyse() {
  local pos=$1 first=$2 next=$3 a k
  case $NAME in
    grep|egrep|fgrep|rg|ag|ack)
      [ "$pos" -eq 0 ] && block read "Do not search with '$NAME': use the Grep tool (regex, path, glob/type filters, -i, -n, -A/-B/-C context, output_mode files_with_matches/content/count, head_limit, multiline)." ;;

    cat|nl|bat)
      if writes_file "${ARGS[@]}"; then
        [ "$(count_files "${ARGS[@]}")" -eq 0 ] && block write "Do not create or overwrite files with '$NAME >' or heredocs: use the Write tool (new file / full rewrite) or the Edit tool (change an existing file)."
        return 0   # cat a b > c: copy/concatenate
      fi
      [ "$pos" -eq 0 ] && just_viewing "$next" && block read "Do not view files with '$NAME': use the Read tool (offset/limit for large files), or the Grep tool for matching lines." ;;

    head|tail)
      [ "$pos" -eq 0 ] || return 0
      for a in "${ARGS[@]}"; do [[ $a =~ ^-[A-Za-z0-9]*[fF] || $a == --follow* ]] && return 0; done
      just_viewing "$next" && block read "Do not view files with '$NAME': use the Read tool with offset/limit to view a line range." ;;

    find|fd|fdfind)
      [ "$pos" -eq 0 ] || return 0
      check_delegated "${ARGS[@]}"
      find_is_advanced "${ARGS[@]}" && return 0
      just_viewing "$next" && block read "Do not list or locate files with '$NAME': use the Glob tool (e.g. pattern '**/*.ts', optional path). To search file contents use the Grep tool." ;;

    sed|gsed)
      if has_inplace_flag "${ARGS[@]}"; then
        block write "Do not edit files with '$NAME -i': use the Edit tool (replace_all: true replaces every occurrence in a file)."
        return 0
      fi
      [ "$pos" -eq 0 ] && just_viewing "$next" && block read "Do not view files with '$NAME': use the Read tool (offset/limit for line ranges) or the Grep tool for matching lines." ;;

    awk|gawk|mawk|nawk)
      for ((k = 0; k < ${#ARGS[@]}; k++)); do
        [ "${ARGS[$k]}" = -i ] && [ "${ARGS[$((k + 1))]:-}" = inplace ] && block write "Do not edit files with '$NAME -i inplace': use the Edit tool."
      done
      [ "$pos" -eq 0 ] && just_viewing "$next" && awk_has_file_args "${ARGS[@]}" && \
        block read "Do not view or extract from files with '$NAME': use the Read tool (line ranges) or the Grep tool (matching lines). Real computation (sums, aggregation) is a valid fallback case." ;;

    perl)
      has_inplace_flag "${ARGS[@]}" && block write "Do not edit files with 'perl -i': use the Edit tool." ;;

    xargs)
      check_delegated "${ARGS[@]}" ;;

    tee)
      case $first in
        echo|printf|cat) block write "Do not write files with '$first … | tee': use the Write tool (new file / full rewrite) or the Edit tool (append or change)." ;;
      esac ;;

    echo|printf)
      writes_file "${ARGS[@]}" && block write "Do not write files with '$NAME >' / '>>': use the Write tool (new file / full rewrite) or the Edit tool (append or change an existing file)." ;;

    # Optional: uncomment to also redirect directory listings to Glob.
    # ls|tree)
    #   [ "$pos" -eq 0 ] && just_viewing "$next" && block read "Do not list files with '$NAME': use the Glob tool." ;;
  esac
  return 0
}

# --- Walk chains and pipelines --------------------------------------------------
IFS=';' read -ra chains <<<"$norm"
for chain in "${chains[@]}"; do
  IFS='|' read -ra stages <<<"$chain"
  names=()
  for s in "${stages[@]}"; do parse_stage "$s"; names+=("$NAME"); done
  for i in "${!stages[@]}"; do
    parse_stage "${stages[$i]}"
    [ -n "$NAME" ] || continue
    analyse "$i" "${names[0]}" "${names[$((i + 1))]:-}"
  done
done

exit 0   # no opinion -> normal permission flow

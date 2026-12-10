#!/usr/bin/env bash
# SeriesSelect.sh
# Wallpaper "series" selection, sourced (not executed) by the installer.
# A series is a folder name under  <root>/sfw/<ratio>/  or  <root>/nsfw/<ratio>/.
#
#   list_series      ROOT y|n RATIO...   -> "name<TAB>sfw|nsfw|both" per distinct series
#   select_series    OUTVAR ROOT y|n RATIO...
#                                       -> fills the array OUTVAR, sets SERIES_FILTERED
#   series_filter_args sfw|nsfw SERIES... -> rsync arguments, one per line
#   list_series_characters ROOT y|n RATIO... -> "series<TAB>character" per line
#
# Inside a series, a wallpaper is  [nsfw-]<firstCharacter>[-<secondCharacter>...]-<n>.<ext>
# (digit-only parts are numbers, "nsfw-" is the NSFW identifier, everything else is a
# character). A series with more than one character can be narrowed to some characters:
# a wallpaper is then copied only if ALL of its characters are selected. After
# select_series, SERIES_EXCLUDE[series] holds the characters left out.
#
# The question is only asked when more than one series is available. It can be
# answered in advance (how Install-Linux-GUI.py drives it) with
#   WC_ANSWER_SERIES  one entry per line: "series" (every character) or
#                     "series:charA+charB" (only those characters), or ALL
# Interactively it is a keyboard menu (see _series_tui): up/down move, space toggles,
# right opens the characters of a series, left goes back, a = all/none, enter confirms.
# Series are marked [*] (everything selected), [-] (only some characters) or [ ] (nothing).
# Without a terminal (piped input) everything is selected.

declare -gA SERIES_CHARS=()      # series -> space separated characters (see load_series_characters)
declare -gA SERIES_EXCLUDE=()    # series -> space separated characters NOT selected

# Distinct series across ALL the given ratios (a series that exists in 16-9 and
# 21-9 is listed once). With y, NSFW-only series are included too.
list_series() {
    local root="$1" withNsfw="$2"; shift 2
    local -A flags=()
    local ratio kind name tag
    for ratio in "$@"; do
        for kind in sfw nsfw; do
            [[ "$kind" == nsfw && "$withNsfw" != y ]] && continue
            [ -d "$root/$kind/$ratio" ] || continue
            tag="${kind:0:1}"                       # s or n (never match "sfw" inside "nsfw")
            while IFS= read -r name; do
                [[ "$name" == .* ]] && continue
                [[ "${flags[$name]:-}" == *"$tag"* ]] || flags[$name]+="$tag"
            done < <(find "$root/$kind/$ratio" -mindepth 1 -maxdepth 1 -type d -printf '%f\n')
        done
    done
    for name in "${!flags[@]}"; do printf '%s\n' "$name"; done | LC_ALL=C sort | while IFS= read -r name; do
        tag="${flags[$name]}"
        if [[ "$tag" == *s* && "$tag" == *n* ]]; then kind=both
        elif [[ "$tag" == *n* ]]; then kind=nsfw
        else kind=sfw; fi
        printf '%s\t%s\n' "$name" "$kind"
    done
}

# Distinct "series<TAB>character" pairs for the given ratios (NSFW folders only with y).
list_series_characters() {
    local root="$1" withNsfw="$2"; shift 2
    local ratio kind
    for ratio in "$@"; do
        for kind in sfw nsfw; do
            [[ "$kind" == nsfw && "$withNsfw" != y ]] && continue
            [ -d "$root/$kind/$ratio" ] || continue
            find "$root/$kind/$ratio" -mindepth 2 -maxdepth 2 -type f -printf '%P\n'
        done
    done | awk -F/ '
        $1 ~ /^\./ { next }
        { n = $2; sub(/\.[^.]*$/, "", n)
          if (tolower(substr(n, 1, 5)) == "nsfw-") n = substr(n, 6)
          k = split(n, a, "-")
          for (i = 1; i <= k; i++) if (a[i] != "" && a[i] !~ /^[0-9]+$/) print $1 "\t" a[i] }' | LC_ALL=C sort -u
}

# load_series_characters ROOT y|n RATIO...   fills SERIES_CHARS
load_series_characters() {
    SERIES_CHARS=()
    local s c
    while IFS=$'\t' read -r s c; do
        SERIES_CHARS[$s]+="${SERIES_CHARS[$s]:+ }$c"
    done < <(list_series_characters "$@")
}

# _series_resolve OUTVAR ANSWER NAME...
#   ANSWER: one entry per line: "series", "series:charA+charB" (exact names) or ALL
# Fills OUTVAR (series) and SERIES_EXCLUDE. Returns 1 when nothing valid was given or something is unknown.
_series_resolve() {
    local -n _res="$1"; local answer="$2"; shift 2
    local -a all=("$@") lines=() want=() have=()
    local -A taken=()
    local line sname cspec c a ticked excluded found bad=0
    _res=(); SERIES_EXCLUDE=()
    mapfile -t lines <<< "$answer"
    for line in "${lines[@]}"; do
        [ -z "$line" ] && continue
        if [ "${line,,}" = all ]; then _res=("${all[@]}"); SERIES_EXCLUDE=(); return 0; fi
        sname=""
        for a in "${all[@]}"; do [[ "$a" == "$line" ]] && { sname="$a"; break; }; done
        if [ -n "$sname" ]; then                          # the whole series
            [[ -n "${taken[$sname]:-}" ]] || { taken[$sname]=1; _res+=("$sname"); }
            unset 'SERIES_EXCLUDE[$sname]'
            continue
        fi
        if [[ "$line" != *:* ]]; then echo "  Unknown series: $line" >&2; bad=1; continue; fi
        cspec="${line#*:}"; line="${line%%:*}"            # series:charA+charB
        for a in "${all[@]}"; do [[ "$a" == "$line" ]] && { sname="$a"; break; }; done
        if [ -z "$sname" ]; then echo "  Unknown series: $line" >&2; bad=1; continue; fi
        read -r -a have <<< "${SERIES_CHARS[$sname]:-}"
        ticked=" "; found=0
        IFS='+' read -r -a want <<< "$cspec"
        for c in "${want[@]}"; do
            [ -z "$c" ] && continue
            if [[ " ${have[*]} " == *" $c "* ]]; then ticked+="$c "; found=1
            else echo "  Unknown character in $sname: $c" >&2; bad=1; fi
        done
        (( found )) || { bad=1; continue; }
        excluded=""
        for c in "${have[@]}"; do [[ "$ticked" == *" $c "* ]] || excluded+="${excluded:+ }$c"; done
        [[ -n "${taken[$sname]:-}" ]] || { taken[$sname]=1; _res+=("$sname"); }
        if [ -n "$excluded" ]; then SERIES_EXCLUDE[$sname]="$excluded"; else unset 'SERIES_EXCLUDE[$sname]'; fi
    done
    (( bad == 0 && ${#_res[@]} > 0 ))
}

# ---- keyboard menu -------------------------------------------------------------------------------
# _tui_key sets TUI_KEY to up down left right pgup pgdn home end space enter esc all or other.
_tui_key() {
    local k rest
    TUI_KEY=other
    IFS= read -rsn1 k || { TUI_KEY=esc; return; }
    case "$k" in
        $'\e')
            IFS= read -rsn2 -t 0.05 rest || true
            case "$rest" in
                '[A'|OA) TUI_KEY=up ;;      '[B'|OB) TUI_KEY=down ;;
                '[C'|OC) TUI_KEY=right ;;   '[D'|OD) TUI_KEY=left ;;
                '[5') IFS= read -rsn1 -t 0.05 _ || true; TUI_KEY=pgup ;;
                '[6') IFS= read -rsn1 -t 0.05 _ || true; TUI_KEY=pgdn ;;
                '[H'|OH) TUI_KEY=home ;;    '[F'|OF) TUI_KEY=end ;;
                '[1'|'[7') IFS= read -rsn1 -t 0.05 _ || true; TUI_KEY=home ;;
                '[4'|'[8') IFS= read -rsn1 -t 0.05 _ || true; TUI_KEY=end ;;
                '') TUI_KEY=esc ;;
            esac ;;
        ' ') TUI_KEY=space ;;
        '')  TUI_KEY=enter ;;
        a|A) TUI_KEY=all ;;
        k)   TUI_KEY=up ;;   j) TUI_KEY=down ;;   l) TUI_KEY=right ;;   h) TUI_KEY=left ;;
    esac
}

# _tui_checklist MODE TITLE HELP COUNT LABEL_FN TOGGLE_FN OPEN_FN ALL_FN STATUS_FN
#   MODE main: enter returns.  MODE sub: enter, left and esc return.
#   The *_FN names are called with the item index (LABEL_FN prints the line, OPEN_FN may be empty).
_tui_checklist() {
    local mode="$1" title="$2" help="$3" n="$4" label_fn="$5" toggle_fn="$6" open_fn="$7" all_fn="$8" status_fn="$9"
    local cur=0 top=0 view rows cols i end line
    (( n > 0 )) || return 0
    while true; do
        read -r rows cols < <(stty size 2>/dev/null) || true
        rows=${rows:-24}; cols=${cols:-80}
        view=$(( rows - 5 )); (( view < 3 )) && view=3
        (( cur < top )) && top=$cur
        (( cur >= top + view )) && top=$(( cur - view + 1 ))
        printf '\e[H\e[J\e[1m%s\e[0m  %s\n\e[2m%s\e[0m\n\n' "$title" "$("$status_fn")" "${help:0:cols-1}"
        end=$(( top + view )); (( end > n )) && end=$n
        for (( i = top; i < end; i++ )); do
            line="$("$label_fn" "$i")"
            line="${line:0:cols-5}"
            if (( i == cur )); then printf '\e[7m > %s\e[0m\n' "$line"; else printf '   %s\n' "$line"; fi
        done
        (( n > view )) && printf '\e[2m   %d-%d of %d\e[0m\n' $(( top + 1 )) "$end" "$n"
        _tui_key
        case "$TUI_KEY" in
            up)    (( cur = cur > 0 ? cur - 1 : n - 1 )) ;;
            down)  (( cur = cur < n - 1 ? cur + 1 : 0 )) ;;
            pgup)  (( cur = cur - view < 0 ? 0 : cur - view )) ;;
            pgdn)  (( cur = cur + view > n - 1 ? n - 1 : cur + view )) ;;
            home)  cur=0 ;;
            end)   cur=$(( n - 1 )) ;;
            space) "$toggle_fn" "$cur" ;;
            all)   "$all_fn" ;;
            right) [ -n "$open_fn" ] && "$open_fn" "$cur" ;;
            enter) return 0 ;;
            left|esc) [ "$mode" = sub ] && return 0 ;;
        esac
    done
}

# state of the menu: _ss_names/_ss_kinds, _ss_sel[series]=0|1 (series without character choice),
# _ss_csel["series|character"]=0|1 (series with several characters)
_ss_multi()  { [[ -n "${_ss_chars[$1]:-}" ]]; }
_ss_ticked() {   # number of ticked characters of series $1
    local c n=0
    for c in ${_ss_chars[$1]}; do [[ "${_ss_csel[$1|$c]}" == 1 ]] && n=$(( n + 1 )); done
    echo "$n"
}
_ss_state() {   # all | some | none
    local name="$1" t total
    if _ss_multi "$name"; then
        t=$(_ss_ticked "$name"); total=$(set -- ${_ss_chars[$name]}; echo $#)
        if (( t == 0 )); then echo none; elif (( t == total )); then echo all; else echo some; fi
    else
        [[ "${_ss_sel[$name]}" == 1 ]] && echo all || echo none
    fi
}
_ss_set() {     # _ss_set series 0|1
    local c
    if _ss_multi "$1"; then for c in ${_ss_chars[$1]}; do _ss_csel[$1|$c]=$2; done; else _ss_sel[$1]=$2; fi
}
_ss_label() {
    local name="${_ss_names[$1]}" mark note="" t total
    case "$(_ss_state "$name")" in all) mark='[*]' ;; some) mark='[-]' ;; *) mark='[ ]' ;; esac
    if _ss_multi "$name"; then
        t=$(_ss_ticked "$name"); total=$(set -- ${_ss_chars[$name]}; echo $#)
        if (( t == total )); then note="  ($total characters)"; else note="  ($t of $total characters)"; fi
    fi
    [ "${_ss_kinds[$1]}" = nsfw ] && note+="  [nsfw only]"
    printf '%s %s%s' "$mark" "$name" "$note"
}
_ss_toggle() {
    local name="${_ss_names[$1]}"
    if [ "$(_ss_state "$name")" = all ]; then _ss_set "$name" 0; else _ss_set "$name" 1; fi
}
_ss_all() {
    local name any_off=0
    for name in "${_ss_names[@]}"; do [ "$(_ss_state "$name")" = all ] || any_off=1; done
    for name in "${_ss_names[@]}"; do _ss_set "$name" $(( any_off )); done
}
_ss_status() {
    local name n=0
    for name in "${_ss_names[@]}"; do [ "$(_ss_state "$name")" = none ] || n=$(( n + 1 )); done
    printf '%d of %d series selected' "$n" "${#_ss_names[@]}"
}
# the character menu of one series
_sc_label()  { local c="${_sc_list[$1]}"; [[ "${_ss_csel[$_sc_series|$c]}" == 1 ]] && printf '[*] %s' "$c" || printf '[ ] %s' "$c"; }
_sc_toggle() { local k="$_sc_series|${_sc_list[$1]}"; _ss_csel[$k]=$(( 1 - _ss_csel[$k] )); }
_sc_all()    { [ "$(_ss_state "$_sc_series")" = all ] && _ss_set "$_sc_series" 0 || _ss_set "$_sc_series" 1; }
_sc_status() { printf '%s of %s characters selected' "$(_ss_ticked "$_sc_series")" "${#_sc_list[@]}"; }
_ss_open() {
    local name="${_ss_names[$1]}"
    _ss_multi "$name" || return 0
    _sc_series="$name"
    read -r -a _sc_list <<< "${_ss_chars[$name]}"
    _tui_checklist sub "Characters in $name" "up/down move   space toggle   a all/none   left or enter back" \
        "${#_sc_list[@]}" _sc_label _sc_toggle "" _sc_all _sc_status
}

# _series_tui NAMES_ARRAY KINDS_ARRAY PICKED_ARRAY : the interactive menu. Fills PICKED and SERIES_EXCLUDE.
_series_tui() {
    local -n _in_names="$1" _in_kinds="$2" _picked="$3"
    local -a _ss_names=("${_in_names[@]}") _ss_kinds=("${_in_kinds[@]}") _sc_list=()
    local -A _ss_sel=() _ss_csel=() _ss_chars=()
    local _sc_series="" name c saved old_int old_term msg=""
    for name in "${_ss_names[@]}"; do
        _ss_sel[$name]=1
        if [ -n "${SERIES_CHARS[$name]:-}" ] && [ "$(set -- ${SERIES_CHARS[$name]}; echo $#)" -gt 1 ]; then
            _ss_chars[$name]="${SERIES_CHARS[$name]}"
            for c in ${SERIES_CHARS[$name]}; do _ss_csel[$name|$c]=1; done
        fi
    done

    saved=$(stty -g 2>/dev/null)
    old_int=$(trap -p SIGINT); old_term=$(trap -p SIGTERM)
    _tui_leave() { printf '\e[?25h\e[?1049l'; [ -n "$saved" ] && stty "$saved" 2>/dev/null; }
    trap '_tui_leave; echo; echo "Installation interrupted. Cleaning up..."; kill 0' SIGINT SIGTERM
    stty -echo 2>/dev/null
    printf '\e[?1049h\e[?25l'
    while true; do
        _tui_checklist main "Wallpaper series" \
            "up/down move  space toggle  right open characters  a all/none  enter confirm" \
            "${#_ss_names[@]}" _ss_label _ss_toggle _ss_open _ss_all _ss_status
        [ "$(_ss_status | cut -d' ' -f1)" != 0 ] && break
        printf '\e[H\e[J\n  Select at least one series (press any key)...'
        IFS= read -rsn1 _ || break
    done
    _tui_leave
    if [ -n "$old_int" ]; then eval "$old_int"; else trap - SIGINT; fi
    if [ -n "$old_term" ]; then eval "$old_term"; else trap - SIGTERM; fi
    unset -f _tui_leave

    _picked=(); SERIES_EXCLUDE=()
    for name in "${_ss_names[@]}"; do
        [ "$(_ss_state "$name")" = none ] && continue
        _picked+=("$name")
        if _ss_multi "$name" && [ "$(_ss_state "$name")" = some ]; then
            msg=""
            for c in ${_ss_chars[$name]}; do [[ "${_ss_csel[$name|$c]}" == 1 ]] || msg+="${msg:+ }$c"; done
            SERIES_EXCLUDE[$name]="$msg"
        fi
    done
}

_series_set_filtered() {   # SERIES_FILTERED when anything is left out
    SERIES_FILTERED=false
    (( ${#_out[@]} < $1 || ${#SERIES_EXCLUDE[@]} > 0 )) && SERIES_FILTERED=true
}

# select_series OUTVAR ROOT y|n RATIO...
# Sets SERIES_FILTERED=true when fewer than all series were picked or characters were left out, so
# callers can leave the copy untouched (no filter rules at all) in the "everything" case.
select_series() {
    local -n _out="$1"; local root="$2" withNsfw="$3"; shift 3
    local -a names=() kinds=() picked=()
    local name kind
    SERIES_FILTERED=false; SERIES_EXCLUDE=()
    while IFS=$'\t' read -r name kind; do
        names+=("$name"); kinds+=("$kind")
    done < <(list_series "$root" "$withNsfw" "$@")
    _out=("${names[@]}")
    (( ${#names[@]} > 1 )) || return 0              # nothing to choose from
    load_series_characters "$root" "$withNsfw" "$@"

    if [ -n "${WC_ANSWER_SERIES:-}" ]; then
        if _series_resolve picked "$WC_ANSWER_SERIES" "${names[@]}"; then
            _out=("${picked[@]}"); _series_set_filtered ${#names[@]}
            return 0
        fi
        echo "WC_ANSWER_SERIES did not match any available series, asking instead." >&2
    fi
    if [ ! -t 0 ] || [ ! -t 1 ] || [ "${TERM:-dumb}" = dumb ]; then
        echo "No terminal to ask on: installing every series."
        return 0
    fi
    _series_tui names kinds picked
    _out=("${picked[@]}"); _series_set_filtered ${#names[@]}
    return 0
}

_rsync_escape() {
    local s="$1"
    s="${s//\\/\\\\}"; s="${s//\*/\\*}"; s="${s//\?/\\?}"; s="${s//\[/\\[}"
    printf '%s' "$s"
}

# series_filter_args sfw|nsfw SERIES...   (one rsync argument per line; use with mapfile)
# For sources like  sfw/16-9  (no trailing slash): the ratio folder is the first path component,
# the series folder the second. Anything not selected is excluded; with --delete that also means
# series (and characters) already on disk but not selected are left alone. Characters left out in
# SERIES_EXCLUDE are excluded by file name: first part, middle part or NSFW-prefixed, so a group
# wallpaper goes as soon as one of its characters is unticked. Exclude rules must come first.
series_filter_args() {
    local kind="$1"; shift
    local s e c ec
    [ "$kind" = sfw ] && echo "--exclude=nsfw-*"
    for s in "$@"; do
        [ -n "${SERIES_EXCLUDE[$s]:-}" ] || continue
        e=$(_rsync_escape "$s")
        for c in ${SERIES_EXCLUDE[$s]}; do
            ec=$(_rsync_escape "$c")
            echo "--exclude=/*/$e/$ec-*"
            echo "--exclude=/*/$e/*-$ec-*"
        done
    done
    if [ "$kind" = sfw ]; then
        echo "--include=/*/"
        for s in "$@"; do e=$(_rsync_escape "$s"); echo "--include=/*/$e/***"; done
    else
        echo "--include=/*/"
        for s in "$@"; do
            e=$(_rsync_escape "$s")
            echo "--include=/*/$e/"
            echo "--include=/*/$e/**/"
            echo "--include=/*/$e/nsfw-*"
            echo "--include=/*/$e/**/nsfw-*"
        done
    fi
    echo "--exclude=*"
}
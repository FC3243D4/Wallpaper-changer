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
# Interactively: numbers / ranges / names as before, "3:fern+frieren" (names or the
# numbers shown by "?3") for some characters of series 3, "?3" lists them.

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

# _series_resolve OUTVAR MODE ANSWER NAME...
#   MODE env:         one entry per line: series, series:charA+charB (exact names) or ALL
#   MODE interactive: numbers, ranges (3-7), names, N:chars (names or numbers) split by spaces/commas, or all
# Fills OUTVAR (series) and SERIES_EXCLUDE. Returns 1 when nothing valid was given or a token is unknown.
_series_resolve() {
    local -n _res="$1"; local mode="$2" answer="$3"; shift 3
    local -a all=("$@") tokens=() want=() have=()
    local -A taken=()
    local tok n a b sname cspec c idx bad=0 ticked excluded found
    _res=(); SERIES_EXCLUDE=()
    if [ "$mode" = env ]; then
        mapfile -t tokens <<< "$answer"
    else
        answer="${answer//,/ }"
        read -r -a tokens <<< "$answer"
    fi
    _series_take() { [[ -n "${taken[$1]:-}" ]] || { taken[$1]=1; _res+=("$1"); }; unset 'SERIES_EXCLUDE[$1]'; }
    # _series_name TEXT -> sets n to the series it names (number in interactive mode), empty if none
    _series_name() {
        n=""
        if [ "$mode" != env ] && [[ "$1" =~ ^[0-9]+$ ]] && (( $1 >= 1 && $1 <= ${#all[@]} )); then n="${all[$1-1]}"; return; fi
        for a in "${all[@]}"; do [[ "$a" == "$1" ]] && { n="$a"; return; }; done
    }
    for tok in "${tokens[@]}"; do
        [ -z "$tok" ] && continue
        case "${tok,,}" in
            all) _res=("${all[@]}"); SERIES_EXCLUDE=(); unset -f _series_take _series_name; return 0 ;;
        esac
        _series_name "$tok"
        if [ -n "$n" ]; then _series_take "$n"; continue; fi
        if [ "$mode" != env ] && [[ "$tok" =~ ^([0-9]+)-([0-9]+)$ ]]; then
            a="${BASH_REMATCH[1]}"; b="${BASH_REMATCH[2]}"
            if (( a >= 1 && b <= ${#all[@]} && a <= b )); then
                for (( idx = a; idx <= b; idx++ )); do _series_take "${all[idx-1]}"; done
                continue
            fi
        fi
        if [[ "$tok" == *:* ]]; then                     # series:charA+charB
            sname="${tok%%:*}"; cspec="${tok#*:}"
            _series_name "$sname"
            if [ -z "$n" ]; then echo "  Unknown series: $sname" >&2; bad=1; continue; fi
            sname="$n"
            read -r -a have <<< "${SERIES_CHARS[$sname]:-}"
            ticked=" "; found=0
            IFS='+' read -r -a want <<< "$cspec"
            for c in "${want[@]}"; do
                [ -z "$c" ] && continue
                if [ "$mode" != env ] && [[ "$c" =~ ^[0-9]+$ ]] && (( c >= 1 && c <= ${#have[@]} )); then c="${have[c-1]}"; fi
                if [[ " ${have[*]} " == *" $c "* ]]; then ticked+="$c "; found=1
                else echo "  Unknown character in $sname: $c" >&2; bad=1; fi
            done
            (( found )) || { bad=1; continue; }
            excluded=""
            for c in "${have[@]}"; do [[ "$ticked" == *" $c "* ]] || excluded+="${excluded:+ }$c"; done
            _series_take "$sname"
            [ -n "$excluded" ] && SERIES_EXCLUDE[$sname]="$excluded"
            continue
        fi
        echo "  Unknown series: $tok" >&2; bad=1
    done
    unset -f _series_take _series_name
    (( bad == 0 && ${#_res[@]} > 0 ))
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
    local -a names=() kinds=() picked=() chars=()
    local name kind i reply
    SERIES_FILTERED=false; SERIES_EXCLUDE=()
    while IFS=$'\t' read -r name kind; do
        names+=("$name"); kinds+=("$kind")
    done < <(list_series "$root" "$withNsfw" "$@")
    _out=("${names[@]}")
    (( ${#names[@]} > 1 )) || return 0              # nothing to choose from
    load_series_characters "$root" "$withNsfw" "$@"

    if [ -n "${WC_ANSWER_SERIES:-}" ]; then
        if _series_resolve picked env "$WC_ANSWER_SERIES" "${names[@]}"; then
            _out=("${picked[@]}"); _series_set_filtered ${#names[@]}
            return 0
        fi
        echo "WC_ANSWER_SERIES did not match any available series, asking instead." >&2
    fi

    echo ""
    echo "Wallpaper series available (${#names[@]}):"
    for i in "${!names[@]}"; do
        read -r -a chars <<< "${SERIES_CHARS[${names[i]}]:-}"
        local note=""
        [ "${kinds[i]}" = nsfw ] && note=" [nsfw only]"
        (( ${#chars[@]} > 1 )) && note+=" (${#chars[@]} characters)"
        printf '%3d) %s%s\n' $((i + 1)) "${names[i]}" "$note"
    done | { command -v column >/dev/null 2>&1 && column -c "${COLUMNS:-100}" || cat; }
    while true; do
        reply=all
        read -r -p "Series to install (numbers, ranges like 3-7, names, 3:charA+charB for some characters, ?3 to list them; 'all' for everything) [all]: " reply || reply=all
        [ -z "${reply//[[:space:]]/}" ] && reply=all
        if [[ "$reply" =~ ^\?([0-9]+)$ ]] && (( BASH_REMATCH[1] >= 1 && BASH_REMATCH[1] <= ${#names[@]} )); then
            name="${names[BASH_REMATCH[1]-1]}"
            read -r -a chars <<< "${SERIES_CHARS[$name]:-}"
            echo "Characters in $name:"
            for i in "${!chars[@]}"; do printf '%3d) %s\n' $((i + 1)) "${chars[i]}"; done | { command -v column >/dev/null 2>&1 && column -c "${COLUMNS:-100}" || cat; }
            continue
        fi
        _series_resolve picked interactive "$reply" "${names[@]}" && break
        echo "Pick at least one valid series."
    done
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
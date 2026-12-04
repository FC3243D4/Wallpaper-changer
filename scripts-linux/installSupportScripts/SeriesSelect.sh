#!/usr/bin/env bash
# SeriesSelect.sh
# Wallpaper "series" selection, sourced (not executed) by the installer.
# A series is a folder name under  <root>/sfw/<ratio>/  or  <root>/nsfw/<ratio>/.
#
#   list_series      ROOT y|n RATIO...   -> "name<TAB>sfw|nsfw|both" per distinct series
#   select_series    OUTVAR ROOT y|n RATIO...
#                                       -> fills the array OUTVAR, sets SERIES_FILTERED
#   series_filter_args sfw|nsfw SERIES... -> rsync arguments, one per line
#
# The question is only asked when more than one series is available. It can be
# answered in advance (how Install-Linux-GUI.py drives it) with
#   WC_ANSWER_SERIES  one series name per line, or ALL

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

# _series_resolve OUTVAR MODE ANSWER NAME...
#   MODE env:         one exact name per line (or ALL)
#   MODE interactive: numbers, ranges (3-7) and exact names split by spaces/commas (or all)
# Returns 1 when nothing valid was given or a token is unknown.
_series_resolve() {
    local -n _res="$1"; local mode="$2" answer="$3"; shift 3
    local -a all=("$@") tokens=()
    local -A taken=()
    local tok n a b bad=0
    _res=()
    if [ "$mode" = env ]; then
        mapfile -t tokens <<< "$answer"
    else
        answer="${answer//,/ }"
        read -r -a tokens <<< "$answer"
    fi
    _series_take() { [[ -n "${taken[$1]:-}" ]] || { taken[$1]=1; _res+=("$1"); }; }
    for tok in "${tokens[@]}"; do
        [ -z "$tok" ] && continue
        case "${tok,,}" in
            all) _res=("${all[@]}"); unset -f _series_take; return 0 ;;
        esac
        if [ "$mode" != env ] && [[ "$tok" =~ ^[0-9]+$ ]] && (( tok >= 1 && tok <= ${#all[@]} )); then
            _series_take "${all[tok-1]}"; continue
        fi
        if [ "$mode" != env ] && [[ "$tok" =~ ^([0-9]+)-([0-9]+)$ ]]; then
            a="${BASH_REMATCH[1]}"; b="${BASH_REMATCH[2]}"
            if (( a >= 1 && b <= ${#all[@]} && a <= b )); then
                for (( n = a; n <= b; n++ )); do _series_take "${all[n-1]}"; done
                continue
            fi
        fi
        n=""
        for a in "${all[@]}"; do [[ "$a" == "$tok" ]] && { n="$a"; break; }; done
        if [ -n "$n" ]; then _series_take "$n"; else echo "  Unknown series: $tok" >&2; bad=1; fi
    done
    unset -f _series_take
    (( bad == 0 && ${#_res[@]} > 0 ))
}

# select_series OUTVAR ROOT y|n RATIO...
# Sets SERIES_FILTERED=true when fewer than all series were picked, so callers can
# leave the copy untouched (no filter rules at all) in the "everything" case.
select_series() {
    local -n _out="$1"; local root="$2" withNsfw="$3"; shift 3
    local -a names=() kinds=() picked=()
    local name kind i reply
    SERIES_FILTERED=false
    while IFS=$'\t' read -r name kind; do
        names+=("$name"); kinds+=("$kind")
    done < <(list_series "$root" "$withNsfw" "$@")
    _out=("${names[@]}")
    (( ${#names[@]} > 1 )) || return 0              # nothing to choose from

    if [ -n "${WC_ANSWER_SERIES:-}" ]; then
        if _series_resolve picked env "$WC_ANSWER_SERIES" "${names[@]}"; then
            _out=("${picked[@]}")
            (( ${#picked[@]} < ${#names[@]} )) && SERIES_FILTERED=true
            return 0
        fi
        echo "WC_ANSWER_SERIES did not match any available series, asking instead." >&2
    fi

    echo ""
    echo "Wallpaper series available (${#names[@]}):"
    for i in "${!names[@]}"; do
        printf '%3d) %s%s\n' $((i + 1)) "${names[i]}" "$([ "${kinds[i]}" = nsfw ] && echo ' [nsfw only]')"
    done | { command -v column >/dev/null 2>&1 && column -c "${COLUMNS:-100}" || cat; }
    while true; do
        reply=all
        read -r -p "Series to install (numbers, ranges like 3-7, or names; 'all' for everything) [all]: " reply || reply=all
        [ -z "${reply//[[:space:]]/}" ] && reply=all
        _series_resolve picked interactive "$reply" "${names[@]}" && break
        echo "Pick at least one valid series."
    done
    _out=("${picked[@]}")
    (( ${#picked[@]} < ${#names[@]} )) && SERIES_FILTERED=true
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
# series already on disk but not selected are left alone.
series_filter_args() {
    local kind="$1"; shift
    local s e
    if [ "$kind" = sfw ]; then
        echo "--exclude=nsfw-*"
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

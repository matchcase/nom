#!/bin/sh
set -eu

nom_root=$(CDPATH='' cd "$(dirname "$0")/.." && pwd -P)

resolve_executable() {
    nom_resolve_path=$1
    nom_resolve_hops=0
    while [ -L "$nom_resolve_path" ]; do
        nom_resolve_hops=$((nom_resolve_hops + 1))
        if [ "$nom_resolve_hops" -gt 40 ]; then
            printf '%s\n' "executable symlink chain is cyclic or too deep" >&2
            return 1
        fi
        nom_resolve_dir=$(
            CDPATH='' cd "$(dirname "$nom_resolve_path")" && pwd -P
        )
        nom_resolve_target=$(readlink "$nom_resolve_path")
        case "$nom_resolve_target" in
            /*) nom_resolve_path=$nom_resolve_target ;;
            *) nom_resolve_path=$nom_resolve_dir/$nom_resolve_target ;;
        esac
    done
    nom_resolve_dir=$(
        CDPATH='' cd "$(dirname "$nom_resolve_path")" && pwd -P
    )
    nom_resolve_path=$nom_resolve_dir/$(basename "$nom_resolve_path")
    if [ ! -f "$nom_resolve_path" ] || [ ! -x "$nom_resolve_path" ]; then
        printf '%s\n' "resolved executable is not a regular executable" >&2
        return 1
    fi
    printf '%s\n' "$nom_resolve_path"
}

require_regular_source() {
    if [ ! -f "$1" ] || [ -L "$1" ]; then
        printf '%s\n' "package source must be a regular non-symlink: $1" >&2
        exit 1
    fi
}

nom_petite=$(resolve_executable "$(command -v petite)")
nom_runtime_dir=${nom_petite%/*}
nom_dist="$nom_root/dist/nom"

require_regular_source "$nom_runtime_dir/petite.boot"
require_regular_source "$nom_root/build/chez/nom.so"
require_regular_source "$nom_root/packaging/chez/nom"
require_regular_source "$nom_root/target/release/nom-tui"

verify_manifest() {
    nom_manifest_root=$1
    [ -d "$nom_manifest_root" ] &&
        [ ! -L "$nom_manifest_root" ] &&
        [ -d "$nom_manifest_root/libexec" ] &&
        [ ! -L "$nom_manifest_root/libexec" ] &&
        [ -f "$nom_manifest_root/libexec/petite" ] &&
        [ ! -L "$nom_manifest_root/libexec/petite" ] &&
        [ -f "$nom_manifest_root/libexec/petite.boot" ] &&
        [ ! -L "$nom_manifest_root/libexec/petite.boot" ] &&
        [ -f "$nom_manifest_root/libexec/nom.so" ] &&
        [ ! -L "$nom_manifest_root/libexec/nom.so" ] &&
        [ -f "$nom_manifest_root/nom" ] &&
        [ ! -L "$nom_manifest_root/nom" ] &&
        [ -f "$nom_manifest_root/nom-tui" ] &&
        [ ! -L "$nom_manifest_root/nom-tui" ] || return 1

    find "$nom_manifest_root" -mindepth 1 -print |
        while IFS= read -r nom_manifest_path; do
            case "$nom_manifest_path" in
                "$nom_manifest_root/libexec" | \
                "$nom_manifest_root/libexec/petite" | \
                "$nom_manifest_root/libexec/petite.boot" | \
                "$nom_manifest_root/libexec/nom.so" | \
                "$nom_manifest_root/nom" | \
                "$nom_manifest_root/nom-tui") ;;
                *) exit 1 ;;
            esac
        done
}

verify_legacy_manifest() {
    nom_manifest_root=$1
    [ -d "$nom_manifest_root" ] &&
        [ ! -L "$nom_manifest_root" ] &&
        [ -d "$nom_manifest_root/libexec" ] &&
        [ ! -L "$nom_manifest_root/libexec" ] &&
        [ -f "$nom_manifest_root/libexec/petite" ] &&
        [ ! -L "$nom_manifest_root/libexec/petite" ] &&
        [ -f "$nom_manifest_root/libexec/petite.boot" ] &&
        [ ! -L "$nom_manifest_root/libexec/petite.boot" ] &&
        [ -f "$nom_manifest_root/libexec/nom.so" ] &&
        [ ! -L "$nom_manifest_root/libexec/nom.so" ] &&
        [ -f "$nom_manifest_root/nom" ] &&
        [ ! -L "$nom_manifest_root/nom" ] || return 1

    find "$nom_manifest_root" -mindepth 1 -print |
        while IFS= read -r nom_manifest_path; do
            case "$nom_manifest_path" in
                "$nom_manifest_root/libexec" | \
                "$nom_manifest_root/libexec/petite" | \
                "$nom_manifest_root/libexec/petite.boot" | \
                "$nom_manifest_root/libexec/nom.so" | \
                "$nom_manifest_root/nom") ;;
                *) exit 1 ;;
            esac
        done
}

verify_replaceable_manifest() {
    verify_manifest "$1" || verify_legacy_manifest "$1"
}

remove_manifest() {
    nom_remove_root=$1
    for nom_remove_file in \
        "$nom_remove_root/libexec/petite" \
        "$nom_remove_root/libexec/petite.boot" \
        "$nom_remove_root/libexec/nom.so" \
        "$nom_remove_root/nom" \
        "$nom_remove_root/nom-tui"
    do
        if [ -e "$nom_remove_file" ]; then
            chmod u+w "$nom_remove_file"
            rm "$nom_remove_file"
        fi
    done
    if [ -d "$nom_remove_root/libexec" ]; then
        rmdir "$nom_remove_root/libexec"
    fi
    if [ -d "$nom_remove_root" ]; then
        rmdir "$nom_remove_root"
    fi
}

mkdir -p "$nom_root/dist"
nom_stage=$(mktemp -d "$nom_root/dist/.nom-stage.XXXXXX")
nom_backup="$nom_root/dist/.nom-backup"
nom_stage_live=true
nom_backup_live=false
cleanup_package() {
    if [ "$nom_stage_live" = true ]; then
        remove_manifest "$nom_stage"
    fi
    if [ "$nom_backup_live" = true ] && [ ! -e "$nom_dist" ]; then
        mv "$nom_backup" "$nom_dist"
        nom_backup_live=false
    fi
}
trap cleanup_package EXIT HUP INT TERM

if [ -e "$nom_backup" ] || [ -L "$nom_backup" ]; then
    verify_replaceable_manifest "$nom_backup" || {
        printf '%s\n' "incomplete package backup requires manual recovery" >&2
        exit 1
    }
    if [ -e "$nom_dist" ] || [ -L "$nom_dist" ]; then
        verify_replaceable_manifest "$nom_dist" || {
            printf '%s\n' "package and backup disagree; refusing recovery" >&2
            exit 1
        }
        remove_manifest "$nom_backup"
    else
        mv "$nom_backup" "$nom_dist"
    fi
fi

mkdir "$nom_stage/libexec"
cp "$nom_petite" "$nom_stage/libexec/petite"
cp "$nom_runtime_dir/petite.boot" "$nom_stage/libexec/petite.boot"
cp "$nom_root/build/chez/nom.so" "$nom_stage/libexec/nom.so"
cp "$nom_root/packaging/chez/nom" "$nom_stage/nom"
cp "$nom_root/target/release/nom-tui" "$nom_stage/nom-tui"
chmod +x "$nom_stage/nom" "$nom_stage/nom-tui" "$nom_stage/libexec/petite"
verify_manifest "$nom_stage" || {
    printf '%s\n' "staged package does not match the exact manifest" >&2
    exit 1
}

if [ -e "$nom_dist" ] || [ -L "$nom_dist" ]; then
    verify_replaceable_manifest "$nom_dist" || {
        printf '%s\n' \
            "existing package has unknown or unsafe entries; refusing replacement" \
            >&2
        exit 1
    }
    if [ -e "$nom_backup" ] || [ -L "$nom_backup" ]; then
        printf '%s\n' "package backup path already exists" >&2
        exit 1
    fi
    mv "$nom_dist" "$nom_backup"
    nom_backup_live=true
fi

mv "$nom_stage" "$nom_dist"
nom_stage_live=false
if [ "$nom_backup_live" = true ]; then
    remove_manifest "$nom_backup"
    nom_backup_live=false
fi
trap - EXIT HUP INT TERM

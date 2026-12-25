#!/bin/sh
set -eu

nom_package=${1:?usage: release-smoke.sh PACKAGE_DIR}
nom_root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)

"$nom_root/scripts/test-tui.sh" "$nom_package"
NOM_PACKAGED_CLI="$nom_package/nom" "$nom_root/scripts/test-cli.sh"

printf '%s\n' "release host: $(uname -srm)"
if command -v ldd >/dev/null 2>&1; then
    printf '%s\n' "nom-tui dynamic dependencies:"
    ldd "$nom_package/nom-tui"
elif command -v otool >/dev/null 2>&1; then
    printf '%s\n' "nom-tui dynamic dependencies:"
    otool -L "$nom_package/nom-tui"
else
    printf '%s\n' "dynamic dependency reporter unavailable"
fi

printf '%s\n' \
    "PASS release smoke: packaged CLI/TUI, Unicode, relocation, dynamic report"

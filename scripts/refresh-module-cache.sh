#!/bin/sh
# Usage: refresh-module-cache.sh <derived-data-dir> [project.yml]
# Run by `make gen` (so before every xcodebuild into $(DD)). When the pin of the
# binary package DreaMailRPGP changed since the last build, its header in
# Build/Products/<config>/include changes under the explicit precompiled module
# built from the old one, and the incremental build fails with "file
# 'dreamail_rpgp.h' has been modified since the module file ... was built".
# Only then the module caches go; the rest of the build dir stays.
set -eu
dd=${1:?derived-data dir}
yml=${2:-project.yml}
stamp="$dd/.rpgp-pin"

# The DreaMailRPGP block of project.yml (url, revision/version/...), nothing else.
pin=$(awk '
	/^  DreaMailRPGP:/ { on = 1; next }
	on && /^ ? ?[^ ]/ { exit }
	on && NF { sub(/^ +/, ""); print }
' "$yml")
[ -n "$pin" ] || { echo "refresh-module-cache: no DreaMailRPGP pin in $yml" >&2; exit 1; }
now=$(printf '%s\n' "$pin" | cksum | awk '{print $1 "-" $2}')

old=$(cat "$stamp" 2>/dev/null || true)
[ "$now" = "$old" ] && exit 0

# No build yet: nothing stale, just record the pin.
if [ -d "$dd/Build" ]; then
	echo "DreaMailRPGP pin changed: clearing the stale Swift module caches in $dd"
	rm -rf "$dd/Build/Intermediates.noindex/SwiftExplicitPrecompiledModules" \
		"$dd/ModuleCache.noindex"
fi
mkdir -p "$dd"
printf '%s\n' "$now" > "$stamp"

#!/bin/sh
set -eu

dest="${LAStoolsLicenseFile:-/opt/LAStools/bin/lastoolslicense.txt}"

if [ -n "${LASTOOLS_LICENSE_DATE:-}" ] && [ -n "${LASTOOLS_LICENSE_HOLDER:-}" ] && [ -n "${LASTOOLS_LICENSE_CODE:-}" ]; then
  printf '%s %s %s\n' "$LASTOOLS_LICENSE_DATE" "$LASTOOLS_LICENSE_HOLDER" "$LASTOOLS_LICENSE_CODE" > "$dest"
fi

exec "$@"

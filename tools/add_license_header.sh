#!/bin/bash
set -euo pipefail

header='# This Source Code Form is subject to the terms of the Zero Engine Public Source
# License, v. 1.0. If a copy of the license was not distributed with this
# file, You can obtain one at https://zain-khan.dev/zeroengine/license/1.0/.'

find ../ -type f -name '*.nim' -print0 | while IFS= read -r -d '' f; do
  tmp=$(mktemp "${f}.XXXXXX")

  {
    printf '%s\n\n' "$header"

    awk '
            BEGIN { top = 1; skip = 0 }
            top {
                if (skip > 0) {
                    skip--
                    next
                }
                if (/^# This Source Code Form is subject to the terms of the (Mozilla Public|Zero Engine Public Source)/) {
                    skip = 2
                    next
                }
                if ($0 == "") next
                top = 0
            }
            { print }
        ' "$f"
  } >"$tmp"

  chmod --reference="$f" "$tmp"
  mv -- "$tmp" "$f"
done

#!/bin/bash
header='# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
'

find . -type f -name '*.nim' | while IFS= read -r f; do
  if ! grep -q "Mozilla Public" "$f"; then
    printf '%s\n' "$header" | cat - "$f" >"$f.tmp" && mv "$f.tmp" "$f"
  fi
done

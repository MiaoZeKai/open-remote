#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
# OpenRemote original portions only. Copyright (c) 2026 pepedd864.
# See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
# Third-party materials retain their own licenses. See THIRD_PARTY.md.

# Forward pub get options such as --offline.
set -euo pipefail
cd "$(dirname "$0")/.."

(
  cd packages/openremote_client
  dart pub get "$@"
  dart test --reporter expanded
)

for package in openremote_native openremote_ui; do
  (
    cd "packages/$package"
    flutter pub get --no-example "$@"
    flutter test --no-pub --reporter expanded
  )
done

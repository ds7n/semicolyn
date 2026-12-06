#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 True Positive LLC
# SPDX-License-Identifier: GPL-3.0-only
#
# Check out the submodules the Apple build needs, and only those: the vendored Mosh
# (scripts/build-mosh-xcframework.sh builds its own protobuf and ncurses from source
# archives, not submodules). Run from the repo root after a non-recursive checkout.
set -euo pipefail

git submodule update --init extern/mosh
git submodule status --recursive

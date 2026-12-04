#!/usr/bin/env sh
# Runs every test suite: framework, starter app and Phase 0 spikes.
# Warnings are errors (-W), so a misspelled attribute name fails the build.
set -e
cd "$(dirname "$0")"
(cd laravel && v -W test .)
(cd starter && v -W test tests)
./spikes/run.sh

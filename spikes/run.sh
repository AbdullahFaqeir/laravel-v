#!/usr/bin/env sh
# Runs every Phase 0 spike with warnings treated as errors.
set -e
cd "$(dirname "$0")"
v -W test s1_context_test.v s1b_checked_any_test.v s2_validate_test.v
(cd s2b && v -W test .)
(cd s3 && v -W test .)
(cd s4 && v -W test .)

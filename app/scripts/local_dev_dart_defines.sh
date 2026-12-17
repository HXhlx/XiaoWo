#!/usr/bin/env bash
# The dart-defines that make a build the account-free local build.
#
# One source of truth: setup.sh passes these to Flutter, and
# validate_mobile_build_config.sh checks the same set, so the build and the
# gate cannot drift apart.
#
# OMI_LOCAL_FORK=true is what turns the account surfaces off. A build without
# it ships the sign-in and the "use a different account" button on the consent
# step, which is exactly what the B17 device run hit (see
# .agent-brief/m14-report.md), so the validator refuses a local_dev build that
# does not declare it.
#
# Prints one KEY=VALUE per line. The embedded backend is a separate, optional
# define: a local build that talks to a dev instance leaves it off.
set -euo pipefail

printf '%s\n' \
  'OMI_APP_PROFILE=local_dev' \
  'OMI_LOCAL_FORK=true'

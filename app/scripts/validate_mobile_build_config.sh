#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "usage: $0 --flavor <dev|prod> [--profile <profile>] [--env-file <path>] [--dart-define KEY=VALUE ...] [--require-explicit-defines]" >&2
}

flavor=''
profile=''
env_file=''
declare -a dart_defines=()
require_explicit_defines=0
while (($#)); do
  case "$1" in
    --flavor)
      [[ $# -ge 2 ]] || { usage; exit 2; }
      flavor="$2"
      shift 2
      ;;
    --profile)
      [[ $# -ge 2 ]] || { usage; exit 2; }
      profile="$2"
      shift 2
      ;;
    --env-file)
      [[ $# -ge 2 ]] || { usage; exit 2; }
      env_file="$2"
      shift 2
      ;;
    --require-explicit-defines)
      require_explicit_defines=1
      shift
      ;;
    --dart-define)
      [[ $# -ge 2 ]] || { usage; exit 2; }
      dart_defines+=("$2")
      shift 2
      ;;
    --dart-define=*)
      dart_defines+=("${1#--dart-define=}")
      shift
      ;;
    *)
      usage
      exit 2
      ;;
  esac
done

case "$flavor" in
  dev)
    expected_profile='local_dev'
    default_env_file='.dev.env'
    ;;
  prod)
    expected_profile='mobile_beta'
    default_env_file='.env'
    ;;
  *)
    echo "ERROR: unsupported mobile flavor '${flavor:-<missing>}' (expected dev or prod)." >&2
    exit 1
    ;;
esac

if [[ -n "$profile" && "$profile" != "$expected_profile" ]]; then
  echo "ERROR: mobile flavor '$flavor' requires OMI_APP_PROFILE=$expected_profile, got '$profile'." >&2
  exit 1
fi

env_file="${env_file:-$default_env_file}"
if [[ ! -f "$env_file" ]]; then
  echo "ERROR: missing $env_file; run setup_app_env $expected_profile before building." >&2
  exit 1
fi

read_setting() {
  local key="$1"
  awk -F= -v key="$key" '$1 == key { value = $2 } END { print value }' "$env_file"
}

for key in USE_WEB_AUTH USE_AUTH_CUSTOM_TOKEN; do
  if [[ "$(read_setting "$key")" != 'true' ]]; then
    echo "ERROR: $env_file must contain $key=true for the supported $flavor/$expected_profile mobile build." >&2
    exit 1
  fi
done

# The dart-defines the build carries.
#
# The caller states the set it builds with: --dart-define KEY=VALUE, or
# OMI_DART_DEFINES for a build that takes them from the environment. A caller
# that passes --require-explicit-defines (CI and the documented manual build)
# must state the set. The canonical fallback below is legacy compatibility only;
# it never masks a missing input on a strict path.
canonical_defines() {
  local script_dir script
  script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  script="$script_dir/local_dev_dart_defines.sh"
  # Run it through bash: this repository keeps new files at mode 644 in a fresh
  # checkout (core.fileMode is off), so the executable bit cannot be relied on.
  [[ -f "$script" ]] || return 1
  bash "$script"
}

declare -a declared_defines=()
for entry in "${dart_defines[@]:-}"; do
  [[ -n "$entry" ]] && declared_defines+=("$entry")
done
if [[ -n "${OMI_DART_DEFINES:-}" ]]; then
  for entry in ${OMI_DART_DEFINES//,/ }; do
    [[ -n "$entry" ]] && declared_defines+=("$entry")
  done
fi

declare -a effective_defines=()
if [[ ${#declared_defines[@]} -gt 0 ]]; then
  effective_defines=("${declared_defines[@]}")
elif [[ "$flavor" == 'dev' ]]; then
  if [[ "$require_explicit_defines" == 1 ]]; then
    echo "ERROR: a dev build must declare its dart-defines; refusing to assume the canonical set." >&2
    echo "       Pass --dart-define KEY=VALUE or OMI_DART_DEFINES from scripts/local_dev_dart_defines.sh." >&2
    exit 1
  fi
  # Legacy callers only: a dev build that states no defines gets the canonical
  # local-dev set. CI passes --require-explicit-defines so a build that drops
  # OMI_LOCAL_FORK cannot pass validation by assumption.
  if ! canonical_defines >/dev/null 2>&1; then
    echo "ERROR: missing the canonical local-dev define set (scripts/local_dev_dart_defines.sh)." >&2
    exit 1
  fi
  while IFS= read -r entry; do
    [[ -n "$entry" ]] && effective_defines+=("$entry")
  done < <(canonical_defines)
fi

# The value of one define; the last declaration wins, as Flutter's does.
define_value() {
  local key="$1" entry value=''
  shift
  for entry in "$@"; do
    if [[ "$entry" == "$key="* ]]; then
      value="${entry#*=}"
    fi
  done
  printf '%s' "$value"
}

require_define() {
  local key="$1" expected="$2" actual
  shift 2
  actual="$(define_value "$key" "$@")"
  if [[ "$actual" != "$expected" ]]; then
    echo "ERROR: the $flavor/$expected_profile mobile build must declare --dart-define=$key=$expected (got '${actual:-<missing>}')." >&2
    echo "       Without it the build ships the account surfaces: the sign-in and the" >&2
    echo "       'use a different account' button on the consent step." >&2
    exit 1
  fi
}

if [[ "$flavor" == 'dev' ]]; then
  # The account-free local build. Both defines decide what the app shows, so a
  # build that drops one is not the build this profile asks for.
  require_define OMI_APP_PROFILE "$expected_profile" "${effective_defines[@]}"
  require_define OMI_LOCAL_FORK true "${effective_defines[@]}"
else
  # The production build keeps its accounts.
  if [[ "$(define_value OMI_LOCAL_FORK "${effective_defines[@]}")" == 'true' ]]; then
    echo "ERROR: the $flavor/$expected_profile mobile build must not declare --dart-define=OMI_LOCAL_FORK=true." >&2
    echo "       That define turns the account surfaces off, and production needs them." >&2
    exit 1
  fi
fi

echo "mobile build config valid: flavor=$flavor profile=$expected_profile env=$env_file"

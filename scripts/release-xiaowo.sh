#!/usr/bin/env bash
#
# Publish a 小蜗 local-fork release.
#
#   scripts/release-xiaowo.sh 0.1.0
#
# What it does, in order:
#   1. writes the version into app/pubspec.yaml (the version authority for local builds)
#   2. builds the signed release APK in app/ with the local-fork defines
#   3. puts the APK and its sha256 on a GitHub release tagged v<version>
#   4. writes website/version.json and the current-version block of the changelog page
#
# What it never does: push a branch, merge, or tag main. The tag points at the commit it was
# given, and that commit has to be on the remote before the script runs.
#
# Running it twice is safe: an existing release is refreshed instead of failing, and the website
# files are rewritten with the same content.
#
# Exit codes:
#   0  done
#   2  wrong arguments
#   3  a tool is missing
#   4  the signing material is missing
#   5  the build failed
#   6  the GitHub release failed
#   7  the website files could not be written
#   8  the release commit is not on the remote

set -euo pipefail

E_USAGE=2
E_PREREQ=3
E_SIGNING=4
E_BUILD=5
E_RELEASE=6
E_WEBSITE=7
E_REMOTE=8

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

DEFAULT_REPO="HXhlx/XiaoWo"
DEFAULT_SIGNING_DIR="${XIAOWO_SIGNING_DIR:-/home/hx/project/audio/XiaoWo}"
DEFAULT_API_BASE_URL="${XIAOWO_API_BASE_URL:-http://127.0.0.1:8100/}"
# http, not https, on purpose: the site's TLS handshake is refused on the way in
# (see website/README.md, "现在的状态"), so an https link does not open. Switch this
# back to https:// once the certificate is reachable — see the redirect stub left in
# website/deploy/nginx-xiaowo.conf.
CHANGELOG_URL="http://xiaowozhushou.icu/changelog/"

usage() {
  cat <<'USAGE'
Usage: scripts/release-xiaowo.sh <version> [options]

  <version>            The version to publish, e.g. 0.1.0. The tag becomes v<version>.

Options:
  --version-code N     The build number of the published APK. Default: the build number in
                       app/pubspec.yaml plus one, so the published build is newer than every
                       build that is already installed.
  --notes TEXT         The release notes.
  --notes-file FILE    Read the release notes from a file instead.
  --repo OWNER/NAME    The GitHub repository. Default: HXhlx/XiaoWo
  --signing-dir DIR    Where key.properties and release.jks live. Default: $XIAOWO_SIGNING_DIR
                       or /home/hx/project/audio/XiaoWo
  --commit SHA         The commit the tag points at. Default: HEAD
  --api-base-url URL   The API base URL the build is compiled with.
  --no-bump-pubspec    Do not write the version into app/pubspec.yaml.
  --skip-build         Do not build; use the APK that is already in app/build.
  --skip-release       Do not touch GitHub; only write the website files.
  --skip-website       Do not write the website files.
  --dry-run            Print what would happen and change nothing.

The release commit must already be on the remote: the script creates the tag at that commit and
never pushes anything.
USAGE
}

VERSION=""
VERSION_CODE=""
NOTES=""
NOTES_FILE=""
REPO="$DEFAULT_REPO"
SIGNING_DIR="$DEFAULT_SIGNING_DIR"
API_BASE_URL="$DEFAULT_API_BASE_URL"
COMMIT=""
BUMP_PUBSPEC=1
DO_BUILD=1
DO_RELEASE=1
DO_WEBSITE=1
DRY_RUN=0

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --version-code)
      VERSION_CODE="${2:-}"
      shift 2
      ;;
    --notes)
      NOTES="${2:-}"
      shift 2
      ;;
    --notes-file)
      NOTES_FILE="${2:-}"
      shift 2
      ;;
    --repo)
      REPO="${2:-}"
      shift 2
      ;;
    --signing-dir)
      SIGNING_DIR="${2:-}"
      shift 2
      ;;
    --commit)
      COMMIT="${2:-}"
      shift 2
      ;;
    --api-base-url)
      API_BASE_URL="${2:-}"
      shift 2
      ;;
    --no-bump-pubspec)
      BUMP_PUBSPEC=0
      shift
      ;;
    --skip-build)
      DO_BUILD=0
      shift
      ;;
    --skip-release)
      DO_RELEASE=0
      shift
      ;;
    --skip-website)
      DO_WEBSITE=0
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --)
      shift
      break
      ;;
    -*)
      echo "FAIL: unknown option $1" >&2
      usage >&2
      exit $E_USAGE
      ;;
    *)
      if [ -n "$VERSION" ]; then
        echo "FAIL: only one version is expected, got '$VERSION' and '$1'" >&2
        exit $E_USAGE
      fi
      VERSION="$1"
      shift
      ;;
  esac
done

fail() {
  local message="$1"
  local code="${2:-$E_USAGE}"
  echo "FAIL: $message" >&2
  exit "$code"
}

[ -n "$VERSION" ] || { usage >&2; exit $E_USAGE; }
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] || fail "the version must look like 0.1.0, got '$VERSION'" $E_USAGE
[ -n "$REPO" ] || fail "--repo needs a value" $E_USAGE

for tool in git python3 sha256sum; do
  command -v "$tool" >/dev/null 2>&1 || fail "$tool is not on PATH" $E_PREREQ
done
if [ "$DO_BUILD" = 1 ]; then
  command -v flutter >/dev/null 2>&1 || fail "flutter is not on PATH" $E_PREREQ
fi
if [ "$DO_RELEASE" = 1 ]; then
  command -v gh >/dev/null 2>&1 || fail "gh is not on PATH" $E_PREREQ
fi

TAG="v$VERSION"
PUBSPEC="app/pubspec.yaml"
VERSION_JSON="website/version.json"
CHANGELOG_PAGE="website/changelog/index.html"
BLOCK_START="<!-- current-version:start -->"
BLOCK_END="<!-- current-version:end -->"

# --- the commit the tag points at -------------------------------------------------
if [ -z "$COMMIT" ]; then
  COMMIT="$(git rev-parse HEAD)"
fi
git cat-file -e "${COMMIT}^{commit}" 2>/dev/null || fail "the commit $COMMIT is not in this checkout" $E_USAGE

# --- the build number --------------------------------------------------------------
CURRENT_VERSION_LINE="$(grep -E '^version:' "$PUBSPEC" | head -1 | sed 's/^version:[[:space:]]*//')"
CURRENT_BUILD_NUMBER="$(printf '%s' "$CURRENT_VERSION_LINE" | sed -n 's/.*+\([0-9]\+\).*/\1/p')"
if [ -z "$CURRENT_BUILD_NUMBER" ]; then
  CURRENT_BUILD_NUMBER=0
fi
# The published manifest is the other half of the truth: a release must be newer than every
# build that is already out there, even when the pubspec bump was never committed.
PUBLISHED_BUILD_NUMBER=""
if [ -f "$VERSION_JSON" ]; then
  PUBLISHED_BUILD_NUMBER="$(sed -n 's/.*"versionCode"[[:space:]]*:[[:space:]]*\([0-9]\+\).*/\1/p' "$VERSION_JSON" | head -1)"
fi
if [ -z "$PUBLISHED_BUILD_NUMBER" ]; then
  PUBLISHED_BUILD_NUMBER=0
fi
if [ -z "$VERSION_CODE" ]; then
  HIGHEST_BUILD_NUMBER="$CURRENT_BUILD_NUMBER"
  if [ "$PUBLISHED_BUILD_NUMBER" -gt "$HIGHEST_BUILD_NUMBER" ]; then
    HIGHEST_BUILD_NUMBER="$PUBLISHED_BUILD_NUMBER"
  fi
  VERSION_CODE="$((HIGHEST_BUILD_NUMBER + 1))"
fi
[[ "$VERSION_CODE" =~ ^[0-9]+$ ]] || fail "--version-code must be a number, got '$VERSION_CODE'" $E_USAGE
[ "$VERSION_CODE" -gt 0 ] || fail "--version-code must be bigger than zero" $E_USAGE

APK_NAME="xiaowo-$VERSION.apk"
SHA_NAME="xiaowo-$VERSION.sha256"
APK_URL="https://github.com/$REPO/releases/download/$TAG/$APK_NAME"

# --- the notes ---------------------------------------------------------------------
if [ -n "$NOTES_FILE" ]; then
  [ -f "$NOTES_FILE" ] || fail "the notes file $NOTES_FILE is not there" $E_USAGE
  NOTES="$(cat "$NOTES_FILE")"
fi
if [ -z "$NOTES" ]; then
  NOTES="小蜗 v$VERSION（本地版）。

下载安装包后，用手机打开它，按提示装上。装完打开小蜗助手，在「设置」→「帮助与关于」里能看到版本号。

小蜗不会自己更新，也不会申请安装权限：想要新版时，在「帮助与关于」里点「检查更新」就行。"
fi

echo "== 小蜗 release =="
echo "  version:      $VERSION (build number $VERSION_CODE)"
echo "  tag:          $TAG -> $COMMIT"
echo "  repository:   $REPO"
echo "  signing dir:  $SIGNING_DIR"
echo "  pubspec:      $CURRENT_VERSION_LINE -> $VERSION+$VERSION_CODE"
echo "  apk url:      $APK_URL"

if [ "$DRY_RUN" = 1 ]; then
  cat <<DRY

== dry run: nothing is built, published or written ==

Would run:
  git rev-parse HEAD                       # $COMMIT
  (cd app && flutter build apk --release --flavor dev \
     --build-name=$VERSION --build-number=$VERSION_CODE \
     --dart-define=OMI_APP_PROFILE=local_dev \
     --dart-define=OMI_EMBEDDED_BACKEND=true \
     --dart-define=OMI_LOCAL_FORK=true \
     --dart-define=OMI_API_BASE_URL=$API_BASE_URL \
     \$(cd app && OMI_BUILD_NUMBER=$VERSION_CODE scripts/build_provenance_dart_defines.sh))
  sha256sum app/build/app/outputs/flutter-apk/app-dev-release.apk
  # write $PUBSPEC: version: $VERSION+$VERSION_CODE (after the build, so the APK comes from the
  # tagged commit itself)
  gh release create $TAG <apk>#$APK_NAME <sha>#$SHA_NAME --repo $REPO --target $COMMIT
  write $VERSION_JSON and the current-version block of $CHANGELOG_PAGE

Would write $VERSION_JSON:
{
  "version": "$VERSION",
  "versionCode": $VERSION_CODE,
  "apkUrl": "$APK_URL",
  "changelogUrl": "$CHANGELOG_URL",
  "releasedAt": "<now, UTC>"
}
DRY
  exit 0
fi

# --- the commit has to be on the remote --------------------------------------------
if [ "$DO_RELEASE" = 1 ]; then
  if ! gh api "repos/$REPO/commits/$COMMIT" --silent >/dev/null 2>&1; then
    fail "the commit $COMMIT is not on $REPO. Push it first; the script never pushes." $E_REMOTE
  fi
fi

# --- 2. the build --------------------------------------------------------------------
KEY_PROPERTIES="app/android/key.properties"
RELEASE_JKS="app/android/app/release.jks"

cleanup_links() {
  for link in "$KEY_PROPERTIES" "$RELEASE_JKS"; do
    if [ -L "$link" ]; then rm -f "$link"; fi
  done
}
trap cleanup_links EXIT

if [ "$DO_BUILD" = 1 ]; then
  for link in "$KEY_PROPERTIES" "$RELEASE_JKS"; do
    if [ -e "$link" ] || [ -L "$link" ]; then
      fail "$link is already there. Remove it first; the script links the signing files itself." $E_SIGNING
    fi
  done
  for needed in "$SIGNING_DIR/$KEY_PROPERTIES" "$SIGNING_DIR/$RELEASE_JKS"; do
    [ -f "$needed" ] || fail "the signing file $needed is not there. Check --signing-dir." $E_SIGNING
  done

  echo "== linking the signing files =="
  ln -s "$(cd "$SIGNING_DIR" && pwd)/$KEY_PROPERTIES" "$KEY_PROPERTIES"
  ln -s "$(cd "$SIGNING_DIR" && pwd)/$RELEASE_JKS" "$RELEASE_JKS"

  echo "== checking the build config =="
  (cd app && bash scripts/validate_mobile_build_config.sh --flavor dev --profile local_dev)

  echo "== building the release APK =="
  # The provenance defines come from the repo's own helper, so the SHA, the dirty flag and the
  # build number are the ones the release contract expects.
  PROVENANCE_ARGS=()
  if [ "$COMMIT" = "$(git rev-parse HEAD)" ]; then
    PROVENANCE_OUT="$(cd app && OMI_BUILD_NUMBER="$VERSION_CODE" scripts/build_provenance_dart_defines.sh)" \
      || fail "could not compute the build provenance defines" $E_BUILD
    while IFS= read -r provenance_def; do
      [ -n "$provenance_def" ] && PROVENANCE_ARGS+=("$provenance_def")
    done <<< "$PROVENANCE_OUT"
  else
    DIRTY=false
    git diff --quiet HEAD -- || DIRTY=true
    PROVENANCE_ARGS=(
      "--dart-define=OMI_GIT_SHA=$COMMIT"
      "--dart-define=OMI_GIT_DIRTY=$DIRTY"
      "--dart-define=OMI_BUILD_NUMBER=$VERSION_CODE"
    )
  fi
  (cd app && flutter build apk --release --flavor dev \
    --build-name="$VERSION" \
    --build-number="$VERSION_CODE" \
    --dart-define=OMI_APP_PROFILE=local_dev \
    --dart-define=OMI_EMBEDDED_BACKEND=true \
    --dart-define=OMI_LOCAL_FORK=true \
    --dart-define=OMI_API_BASE_URL="$API_BASE_URL" \
    "${PROVENANCE_ARGS[@]}") || fail "the build failed" $E_BUILD
fi

# --- 3. the version in pubspec.yaml -------------------------------------------------
# Written after the build, so the APK is built from the tagged commit itself and its provenance
# says so. The pubspec is the version authority for local and dev builds, so it has to carry the
# published version once the release is out.
if [ "$BUMP_PUBSPEC" = 1 ]; then
  python3 - "$PUBSPEC" "$VERSION" "$VERSION_CODE" <<'PY'
import re, sys
path, version, code = sys.argv[1], sys.argv[2], sys.argv[3]
text = open(path, encoding='utf-8').read()
new = re.sub(r'(?m)^version:.*$', f'version: {version}+{code}', text, count=1)
if new == text:
    print(f'FAIL: {path} has no version line', file=sys.stderr)
    raise SystemExit(1)
open(path, 'w', encoding='utf-8').write(new)
print(f'version: {version}+{code}')
PY
fi

APK="app/build/app/outputs/flutter-apk/app-dev-release.apk"
if [ ! -f "$APK" ]; then
  APK="$(ls -t app/build/app/outputs/flutter-apk/*-release.apk 2>/dev/null | head -1 || true)"
fi
[ -n "$APK" ] && [ -f "$APK" ] || fail "there is no release APK in app/build. Build it, or drop --skip-build." $E_BUILD

SHA256="$(sha256sum "$APK" | awk '{print $1}')"
SHA_FILE="$(dirname "$APK")/$SHA_NAME"
printf '%s  %s\n' "$SHA256" "$APK_NAME" > "$SHA_FILE"
echo "== the APK =="
echo "  file:   $APK"
echo "  sha256: $SHA256"

# --- 4. the GitHub release -------------------------------------------------------------
if [ "$DO_RELEASE" = 1 ]; then
  RELEASE_NOTES="$NOTES

sha256 ($APK_NAME): $SHA256"
  if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
    echo "== release $TAG already exists: refreshing it =="
    gh release upload "$TAG" "$APK#$APK_NAME" --repo "$REPO" --clobber || fail "could not upload the APK" $E_RELEASE
    gh release upload "$TAG" "$SHA_FILE#$SHA_NAME" --repo "$REPO" --clobber || fail "could not upload the sha256" $E_RELEASE
    gh release edit "$TAG" --repo "$REPO" --title "小蜗 v$VERSION" --notes "$RELEASE_NOTES" >/dev/null \
      || fail "could not update the notes of $TAG" $E_RELEASE
  else
    echo "== creating the release $TAG =="
    gh release create "$TAG" "$APK#$APK_NAME" "$SHA_FILE#$SHA_NAME" \
      --repo "$REPO" --title "小蜗 v$VERSION" --notes "$RELEASE_NOTES" --target "$COMMIT" \
      || fail "could not create the release $TAG" $E_RELEASE
  fi
  echo "  release: https://github.com/$REPO/releases/tag/$TAG"
fi

# --- 5. the website ---------------------------------------------------------------------
if [ "$DO_WEBSITE" = 1 ]; then
  echo "== writing the website files =="
  python3 - "$VERSION_JSON" "$VERSION" "$VERSION_CODE" "$APK_URL" "$CHANGELOG_URL" "$TAG" "$CHANGELOG_PAGE" "$BLOCK_START" "$BLOCK_END" <<'PY'
import datetime, json, sys

(version_json, version, code, apk_url, changelog_url, tag, changelog_page, block_start, block_end) = sys.argv[1:10]

released_at = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0).isoformat().replace('+00:00', 'Z')

manifest = {
    'version': version,
    'versionCode': int(code),
    'apkUrl': apk_url,
    'changelogUrl': changelog_url,
    'releasedAt': released_at,
}
with open(version_json, 'w', encoding='utf-8') as f:
    json.dump(manifest, f, ensure_ascii=False, indent=2)
    f.write('\n')

card = f'''<div class="card" id="current-version">
  <h2>当前版本 v{version}</h2>
  <p>{released_at[:10]} 发布。这是给安卓手机装的版本，自己装、自己更新。</p>
  <p style="margin-top:1rem"><a class="btn btn-primary" href="{apk_url}">下载安装包（APK）</a></p>
  <p class="note" style="margin-top:1rem">用手机浏览器打开下载好的安装包，按提示装上就行。小蜗不会自己安装，也不会申请安装权限；想看新版本时，在「设置」→「帮助与关于」里点「检查更新」。这一版改了什么，看下面的<a href="#v{version}">v{version}</a>。</p>
</div>'''

page = open(changelog_page, encoding='utf-8').read()
if block_start not in page or block_end not in page:
    print(f'FAIL: {changelog_page} has no {block_start} .. {block_end} block', file=sys.stderr)
    raise SystemExit(1)

# Replace the marked region, keeping the indentation the start marker sits at.
start = page.index(block_start)
end = page.index(block_end) + len(block_end)
line_start = page.rfind(chr(10), 0, start) + 1
indent = page[line_start:start]
if indent.strip():
    print(f'FAIL: the {block_start} marker is not alone on its line', file=sys.stderr)
    raise SystemExit(1)
block = indent + block_start + chr(10) + chr(10).join(indent + line for line in card.split(chr(10))) + chr(10) + indent + block_end
open(changelog_page, 'w', encoding='utf-8').write(page[:line_start] + block + page[end:])
print(f'wrote {version_json} and the current-version block of {changelog_page}')
PY
  cat "$VERSION_JSON"
fi

echo
echo "== done =="
echo "  release:  https://github.com/$REPO/releases/tag/$TAG"
echo "  manifest: $VERSION_JSON"
echo "  next: commit the pubspec and website changes, push them, and run website/deploy/deploy.ps1"

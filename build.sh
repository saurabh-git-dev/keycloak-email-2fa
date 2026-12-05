#!/usr/bin/env bash
#
# Builds the Social Rivals email OTP provider for Keycloak:
# upstream keycloak-2fa-email-authenticator (git submodule, pinned to a tag)
# + our patches in patches/, compiled against the Keycloak version we run.
#
# Usage:
#   ./build.sh [--out DIR] [--test] [--docker]
#
#   --out DIR   also copy the jar into DIR (e.g. ../../providers)
#   --test      run upstream's unit tests (skipped by default)
#   --docker    build in a Maven container even if mvn is installed locally
#
# Environment:
#   KEYCLOAK_VERSION   Keycloak version to compile against (default below)
#
# Output: dist/keycloak-email-2fa.jar
#
set -euo pipefail

KEYCLOAK_VERSION="${KEYCLOAK_VERSION:-26.8.2}"
MAVEN_IMAGE="${MAVEN_IMAGE:-maven:3.9-eclipse-temurin-21}"
JAR_NAME="keycloak-email-2fa.jar"

OUT_DIR=""
RUN_TESTS=false
FORCE_DOCKER=false
while [ $# -gt 0 ]; do
    case "$1" in
        --out) OUT_DIR="$2"; shift 2 ;;
        --test) RUN_TESTS=true; shift ;;
        --docker) FORCE_DOCKER=true; shift ;;
        -h|--help) sed -n '2,19p' "$0"; exit 0 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"
SRC="$ROOT/build/src"

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }

# 1. Upstream source at the pinned commit.
# upstream.ref pins the commit ("<sha> <tag>"). It must match the upstream submodule; it exists
# so a checkout without nested submodules (e.g. Dokploy) can still build the same source.
UPSTREAM_REPO="https://github.com/mesutpiskin/keycloak-2fa-email-authenticator"
read -r PIN_SHA PIN_TAG < "$ROOT/upstream.ref"
[ -n "$PIN_SHA" ] || { echo "upstream.ref is empty" >&2; exit 1; }

if [ ! -f upstream/pom.xml ] && git rev-parse --git-dir >/dev/null 2>&1; then
    log "Fetching upstream submodule"
    git submodule update --init upstream || true
fi
if git -C upstream rev-parse --verify -q HEAD >/dev/null 2>&1; then
    UPSTREAM_MODE=git        # submodule checkout
    head_sha="$(git -C upstream rev-parse HEAD)"
    if [ "$head_sha" != "$PIN_SHA" ]; then
        echo "upstream/ is at $head_sha but upstream.ref pins $PIN_SHA." >&2
        echo "After moving the submodule, update upstream.ref (see README)." >&2
        exit 1
    fi
    UPSTREAM_DESC="$(git -C upstream describe --tags --always)"
elif [ -f upstream/pom.xml ]; then
    UPSTREAM_MODE=copy       # submodule files without git metadata (Docker build context)
    UPSTREAM_DESC="$PIN_TAG (upstream/ copy)"
else
    UPSTREAM_MODE=download   # submodule not checked out at all
    UPSTREAM_DESC="$PIN_TAG ($PIN_SHA, downloaded)"
fi
log "Upstream: $UPSTREAM_DESC"

# 2. Fresh copy of the pinned upstream tree (the submodule itself stays untouched).
rm -rf "$ROOT/build"
mkdir -p "$SRC"
case "$UPSTREAM_MODE" in
    git) git -C upstream archive --format=tar HEAD | tar -x -C "$SRC" ;;
    copy) tar -C upstream --exclude=./.git -cf - . | tar -x -C "$SRC" ;;
    download)
        curl -fsSL "$UPSTREAM_REPO/archive/$PIN_SHA.tar.gz" | tar -xz -C "$SRC" --strip-components=1
        [ -f "$SRC/pom.xml" ] || { echo "Download of upstream $PIN_SHA failed" >&2; exit 1; }
        ;;
esac

# build/src lies inside this repository, and `git apply` run from a subdirectory of a repo
# silently skips every path outside that subdirectory. Make the copy its own throwaway repo
# so patch paths resolve against it, and commit the pristine tree to detect no-op patches.
git -C "$SRC" init -q
git -C "$SRC" config core.autocrlf false
# A plain copy of a Windows checkout has CRLF line endings, but the patches use LF.
# Normalise text files to LF on the way in, then rewrite the tree from the index.
git -C "$SRC" -c core.autocrlf=input add -A
git -C "$SRC" -c user.name=build -c user.email=build@localhost commit -q -m upstream
git -C "$SRC" rm -r -q --cached .
git -C "$SRC" reset -q --hard

# 3. Apply our patches in order.
shopt -s nullglob
patches=("$ROOT"/patches/*.patch)
for p in "${patches[@]}"; do
    log "Applying $(basename "$p")"
    git -C "$SRC" apply --whitespace=nowarn "$p" || {
        echo "Patch $(basename "$p") does not apply to $UPSTREAM_DESC." >&2
        echo "Rebase the patches after moving the upstream submodule (see README)." >&2
        exit 1
    }
    if git -C "$SRC" diff --quiet; then
        echo "Patch $(basename "$p") changed nothing." >&2
        exit 1
    fi
    git -C "$SRC" -c user.name=build -c user.email=build@localhost commit -q -am "$(basename "$p")"
done

# 4. Build.
MVN_ARGS=(-B -ntp clean package "-Dkeycloak.version=$KEYCLOAK_VERSION")
$RUN_TESTS || MVN_ARGS+=(-DskipTests)

if ! $FORCE_DOCKER && command -v mvn >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
    log "Building with local Maven against Keycloak $KEYCLOAK_VERSION"
    (cd "$SRC" && mvn "${MVN_ARGS[@]}")
else
    command -v docker >/dev/null 2>&1 || { echo "Need either mvn + java, or docker." >&2; exit 1; }
    log "Building in $MAVEN_IMAGE against Keycloak $KEYCLOAK_VERSION"
    HOST_SRC="$SRC"
    # Git Bash on Windows: give docker a Windows path and stop MSYS rewriting /src.
    if pwd -W >/dev/null 2>&1; then HOST_SRC="$(cd "$SRC" && pwd -W)"; fi
    MSYS_NO_PATHCONV=1 docker run --rm \
        -v "$HOST_SRC:/src" \
        -v keycloak-email-2fa-m2:/root/.m2 \
        -w /src \
        "$MAVEN_IMAGE" mvn "${MVN_ARGS[@]}"
fi

# 5. Collect the jar.
built=""
for j in "$SRC"/target/keycloak-2fa-email-authenticator-*.jar; do
    case "$j" in *-sources.jar|*-javadoc.jar) continue ;; esac
    built="$j"
done
[ -n "$built" ] || { echo "Build produced no jar in $SRC/target" >&2; exit 1; }

mkdir -p "$ROOT/dist"
cp "$built" "$ROOT/dist/$JAR_NAME"
log "Built dist/$JAR_NAME"

if [ -n "$OUT_DIR" ]; then
    mkdir -p "$OUT_DIR"
    cp "$built" "$OUT_DIR/$JAR_NAME"
    log "Copied to $OUT_DIR/$JAR_NAME"
fi

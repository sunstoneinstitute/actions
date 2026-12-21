#!/usr/bin/env bash
# Verify that a pushed release tag is a signed annotated tag from a trusted key.
# Inputs come from the environment (see action.yml):
#   ALLOWED_SIGNERS  trusted keys, ssh-keygen ALLOWED SIGNERS format (required)
#   TAG              tag name, e.g. v1.2.3
#   REF_TYPE         github.ref_type of the run, must be "tag"
#   EXPECTED_SHA     commit the triggering push put the tag on
#   REPO_URL         clone URL of the repository
#   DEFAULT_BRANCH   branch the tagged commit must be reachable from
#   TOKEN            optional token for private repositories
# Fetches the tag itself, so it needs no checkout and never reads files from
# the tagged tree.
set -euo pipefail

fail() { echo "::error::verify-release-tag: $*"; exit 1; }

[ "${REF_TYPE:-}" = tag ] || fail "run from a tag ref, not ${REF_TYPE:-an unknown ref type} '${TAG:-}'"
[ -n "${TAG:-}" ] || fail "no tag name"
case "$TAG" in -*) fail "tag name '${TAG}' starts with '-'" ;; esac
[ -n "${ALLOWED_SIGNERS:-}" ] || fail "allowed-signers is empty (is the org variable SUNSTONE_ALLOWED_TAG_SIGNERS shared with this repository?)"
command -v ssh-keygen >/dev/null || fail "ssh-keygen is not installed on this runner"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
signers="$work/allowed_signers"
printf '%s\n' "$ALLOWED_SIGNERS" > "$signers"

if [ -n "${TOKEN:-}" ]; then
  # Pass the token through the environment so it never appears in argv.
  export GIT_CONFIG_COUNT=1
  export GIT_CONFIG_KEY_0="http.extraheader"
  GIT_CONFIG_VALUE_0="AUTHORIZATION: basic $(printf 'x-access-token:%s' "$TOKEN" | base64 | tr -d '\n')"
  export GIT_CONFIG_VALUE_0
fi

git init -q "$work/repo"
cd "$work/repo"
ref="refs/tags/${TAG}"
branch_ref="refs/remotes/origin/${DEFAULT_BRANCH}"
# Treeless: commit history for the ancestry check, no file contents.
git fetch -q --no-tags --filter=tree:0 "$REPO_URL" \
  "+${ref}:${ref}" "+refs/heads/${DEFAULT_BRANCH}:${branch_ref}" \
  || fail "could not fetch ${TAG} and ${DEFAULT_BRANCH} from ${REPO_URL}"

[ "$(git cat-file -t "$ref")" = tag ] || fail "${TAG} is not an annotated tag"
name=$(git cat-file tag "$ref" | sed -n '/^$/q; s/^tag //p')
[ "$name" = "$TAG" ] || fail "tag object is named '${name}', not ${TAG}"
commit=$(git rev-parse "${ref}^{commit}")
[ "$EXPECTED_SHA" = "$commit" ] || [ "$EXPECTED_SHA" = "$(git rev-parse "$ref")" ] \
  || fail "${TAG} moved since the push (expected ${EXPECTED_SHA}, now ${commit})"
git merge-base --is-ancestor "$commit" "$branch_ref" \
  || fail "${TAG} (${commit}) is not reachable from ${DEFAULT_BRANCH}"
git -c gpg.format=ssh -c gpg.ssh.program=ssh-keygen \
  -c gpg.ssh.allowedSignersFile="$signers" \
  -c gpg.openpgp.program=false -c gpg.x509.program=false \
  -c gpg.minTrustLevel=fully verify-tag "$(git rev-parse --verify "${ref}^{tag}")" \
  || fail "${TAG} is not SSH-signed by a key in allowed-signers"

echo "verify-release-tag: ${TAG} OK (${commit})"
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  echo "commit=${commit}" >> "$GITHUB_OUTPUT"
fi

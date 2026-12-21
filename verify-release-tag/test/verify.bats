#!/usr/bin/env bats

# Each test builds a throwaway origin with a signed tag v1.0.0 on main and runs
# verify.sh against it the way the action does.

setup() {
  SCRIPT="$BATS_TEST_DIRNAME/../verify.sh"
  T="$(mktemp -d)"
  export GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1
  git config --global user.name test
  git config --global user.email test@example.com
  git config --global init.defaultBranch main
  git config --global protocol.file.allow always
  ssh-keygen -q -t ed25519 -N '' -f "$T/good"
  ssh-keygen -q -t ed25519 -N '' -f "$T/other"
  git init -q "$T/origin"
  cd "$T/origin"
  git commit -q --allow-empty -m one
  sign good v1.0.0
  export ALLOWED_SIGNERS="release@example.com namespaces=\"git\" $(cut -d' ' -f1,2 "$T/good.pub")"
  export TAG=v1.0.0 REF_TYPE=tag DEFAULT_BRANCH=main REPO_URL="$T/origin" TOKEN=
  EXPECTED_SHA="$(git rev-parse HEAD)"
  export EXPECTED_SHA
}

teardown() {
  rm -rf "$T"
}

# sign <key> <tag> [<commit>]
sign() {
  git -c gpg.format=ssh -c gpg.ssh.program=ssh-keygen -c user.signingkey="$T/$1.pub" \
    tag -s "$2" -m "Release $2" ${3:+"$3"}
}

@test "accepts a signed annotated tag on the default branch" {
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"v1.0.0 OK"* ]]
}

@test "rejects a run that is not on a tag ref" {
  REF_TYPE=branch run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"run from a tag ref"* ]]
}

@test "rejects an empty signer list" {
  ALLOWED_SIGNERS="" run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"allowed-signers is empty"* ]]
}

@test "rejects a lightweight tag" {
  git tag v1.0.1
  TAG=v1.0.1 run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"not an annotated tag"* ]]
}

@test "rejects an unsigned annotated tag" {
  git tag -a v1.0.1 -m unsigned
  TAG=v1.0.1 run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"not SSH-signed by a key in allowed-signers"* ]]
}

@test "rejects a tag signed by a key that is not listed" {
  sign other v1.0.1
  TAG=v1.0.1 run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"not SSH-signed by a key in allowed-signers"* ]]
}

@test "rejects a signed tag object replayed under another name" {
  git update-ref refs/tags/v2.0.0 "$(git rev-parse refs/tags/v1.0.0)"
  TAG=v2.0.0 run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"tag object is named 'v1.0.0'"* ]]
}

@test "rejects a tag that moved after the push" {
  EXPECTED_SHA=0000000000000000000000000000000000000000 run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"moved since the push"* ]]
}

@test "rejects a tagged commit that is not on the default branch" {
  git switch -q -c side
  git commit -q --allow-empty -m side
  sign good v1.0.1
  EXPECTED_SHA="$(git rev-parse HEAD)" TAG=v1.0.1 run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"not reachable from main"* ]]
}

@test "ignores an allowed_signers file inside the tagged tree" {
  mkdir -p .github
  echo "evil@example.com namespaces=\"git\" $(cut -d' ' -f1,2 "$T/other.pub")" > .github/allowed_signers
  git add .github/allowed_signers
  git commit -q -m "add own signer"
  sign other v1.0.1
  EXPECTED_SHA="$(git rev-parse HEAD)" TAG=v1.0.1 run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"not SSH-signed by a key in allowed-signers"* ]]
}

@test "rejects a tag name that git would parse as an option" {
  obj="$(git cat-file -p v1.0.0 | sed -n 's/^object //p')"
  tagobj="$(printf 'object %s\ntype commit\ntag --no-column\ntagger t <t@example.com> 0 +0000\n\nunsigned\n' "$obj" | git mktag)"
  git update-ref -- refs/tags/--no-column "$tagobj"
  TAG=--no-column run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"starts with '-'"* ]]
}

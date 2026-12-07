#!/usr/bin/env bash
# Run with bash or zsh. Set RUN_DOCKER_TESTS=1 to verify mounts with a local
# alpine:3.20 image as well; fixtures never read the invoking user's SSH files.
# Variables below are consumed by the dynamically sourced _run_docker.
# shellcheck disable=SC2034
set -e

TEST_REPO=${TEST_REPO:-$(cd "$(dirname "$0")/.." && pwd)}
TEST_ROOT=$(cd "$(mktemp -d "${TEST_REPO}/.ssh-config-test.XXXXXX")" && pwd -P)
trap 'rm -rf "$TEST_ROOT"' EXIT
mkdir -p "$TEST_ROOT/project" "$TEST_ROOT/dotfiles/tree"
new_ssh_fixture() {
    TEST_HOST="$TEST_ROOT/$1"
    mkdir -p "$TEST_HOST/.ssh"
}
source "$TEST_REPO/lib/docker_utils.sh"

_host_home_dir() { printf '%s\n' "$TEST_HOST"; }
_prepare_container_identity() { _CONTAINER_PASSWD_FILE=''; _CONTAINER_GROUP_FILE=''; }
TEST_UNAME=Linux
uname() { printf '%s\n' "$TEST_UNAME"; }

_test_runtime() {
    TEST_CONFIG_MOUNT=''
    while [[ $# -gt 0 ]]; do
        if [[ "$1" == -v ]]; then
            shift
            case "$1" in
                "$TEST_ROOT/dotfiles/"*) TEST_CONFIG_MOUNT="$1" ;;
            esac
        fi
        shift
    done
}

PROJECT_TOP="$TEST_ROOT/project"
WORKSPACE_PATH=/workspace
VOLUME_NAME=ssh-config-test
POKY_TMP_DIR=poky_tmp
WORKDIR_UID=1000
WORKDIR_GID=1000
POKY_IMAGE=unused-test-image
CONTAINER_CMD=_test_runtime
SSH_AUTH_SOCK=''

assert_equal() {
    if [[ "$1" != "$2" ]]; then
        printf 'FAIL: expected [%s], got [%s]\n' "$2" "$1" >&2
        exit 1
    fi
}

check_config() {
    local label="$1" expected_mount="$2"
    _run_docker false linux/amd64 true > "$TEST_ROOT/run.log"
    assert_equal "$TEST_CONFIG_MOUNT" "$expected_mount"
    if [[ "${RUN_DOCKER_TESTS:-0}" == 1 ]]; then
        if [[ -n "$TEST_CONFIG_MOUNT" ]]; then
            docker run --rm --network none --read-only \
                -v "$TEST_HOST/.ssh:/home/vari/.ssh:ro" \
                -v "$TEST_CONFIG_MOUNT" \
                alpine:3.20 cat /home/vari/.ssh/config > "$TEST_ROOT/container-config"
        else
            docker run --rm --network none --read-only \
                -v "$TEST_HOST/.ssh:/home/vari/.ssh:ro" \
                alpine:3.20 cat /home/vari/.ssh/config > "$TEST_ROOT/container-config"
        fi
        cmp "$TEST_ROOT/dotfiles/config" "$TEST_ROOT/container-config"
    fi
    printf 'PASS: %s\n' "$label"
}

printf 'Host review-fixture\n    HostName expected.invalid\n' > "$TEST_ROOT/dotfiles/config"
new_ssh_fixture regular
cp "$TEST_ROOT/dotfiles/config" "$TEST_HOST/.ssh/config"
check_config 'regular config keeps existing directory bind' ''
rm "$TEST_HOST/.ssh/config"

new_ssh_fixture relative
cp "$TEST_ROOT/dotfiles/config" "$TEST_HOST/.ssh/local-config"
ln -s local-config "$TEST_HOST/.ssh/config"
check_config 'relative config within .ssh keeps existing directory bind' ''
rm "$TEST_HOST/.ssh/config"

new_ssh_fixture absolute
ln -s "$TEST_ROOT/dotfiles/config" "$TEST_HOST/.ssh/config"
check_config 'absolute config symlink' "$TEST_ROOT/dotfiles/config:$TEST_ROOT/dotfiles/config:ro"
rm "$TEST_HOST/.ssh/config"

ln -s "$TEST_ROOT/dotfiles/config" "$TEST_ROOT/dotfiles/intermediate"
new_ssh_fixture file-chain
ln -s "$TEST_ROOT/dotfiles/intermediate" "$TEST_HOST/.ssh/config"
check_config 'chained file symlinks mount the immediate target' "$TEST_ROOT/dotfiles/config:$TEST_ROOT/dotfiles/intermediate:ro"
rm "$TEST_HOST/.ssh/config"

cp "$TEST_ROOT/dotfiles/config" "$TEST_ROOT/dotfiles/tree/config"
ln -s "$TEST_ROOT/dotfiles/tree" "$TEST_ROOT/dotfiles/current"
new_ssh_fixture directory-chain
ln -s "$TEST_ROOT/dotfiles/current/config" "$TEST_HOST/.ssh/config"
check_config 'symlinked target directory' "$TEST_ROOT/dotfiles/tree/config:$TEST_ROOT/dotfiles/current/config:ro"
rm "$TEST_HOST/.ssh/config"

new_ssh_fixture relative-to-absolute
mkdir -p "$TEST_HOST/.ssh/config.d"
ln -s "$TEST_ROOT/dotfiles/config" "$TEST_HOST/.ssh/config.d/managed"
ln -s config.d/managed "$TEST_HOST/.ssh/config"
check_config 'relative link to an absolute link' "$TEST_ROOT/dotfiles/config:$TEST_ROOT/dotfiles/config:ro"
rm "$TEST_HOST/.ssh/config"

new_ssh_fixture broken
ln -s "$TEST_ROOT/dotfiles/missing" "$TEST_HOST/.ssh/config"
_run_docker false linux/amd64 true > "$TEST_ROOT/run.log"
assert_equal "$TEST_CONFIG_MOUNT" ''
printf 'PASS: broken config symlink adds no invalid bind mount\n'

TEST_UNAME=Darwin
new_ssh_fixture outside-home
ln -s "$TEST_ROOT/dotfiles/config" "$TEST_HOST/.ssh/config"
_run_docker false linux/amd64 true > "$TEST_ROOT/run.log" 2>&1
assert_equal "$TEST_CONFIG_MOUNT" ''
grep -q 'may not be shared' "$TEST_ROOT/run.log"
printf 'PASS: macOS skips a config outside the host home\n'

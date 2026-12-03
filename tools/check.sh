#!/usr/bin/env bash
#
# Everything this repository checks, in one run.
#
#   tools/check.sh
#
# Exit 0: everything ran and passed. 1: something failed. 2: nothing failed but
# something could not run -- no cargo, Clippy, rustfmt or jq -- which is a
# different answer from "clean" and is reported as one. A check that examined
# nothing must not be counted as a check that found nothing.
#
# The same three statuses as jayos's suites, because jayos's installer runs its
# own copy of the contract check against this repository's output and reads
# them the same way.

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 2

FAILED=()
SKIPPED=()

step() { printf '\n\033[1m%s\033[0m\n' "$1"; }

# run <name> <command...>: 0 passes, 2 is "could not run", anything else fails.
run() {
    local name="$1"
    shift
    "$@"
    case $? in
        0) ;;
        2) SKIPPED+=("$name") ;;
        *) FAILED+=("$name") ;;
    esac
}

step "shell syntax"
syntax() {
    local f bad=0
    while IFS= read -r f; do
        bash -n "$f" || { echo "  syntax error in $f"; bad=1; }
    done < <(git ls-files '*.sh' 'packaging/arch/PKGBUILD' 2>/dev/null)
    return "$bad"
}
run "shell syntax" syntax

step "cargo test, clippy and rustfmt"
# .cargo/config.toml links the tests with mold. Where mold is not installed
# an empty RUSTFLAGS, which cargo takes in place of that file's flags, links
# them with Rust's own linker instead, and the link is listed as not
# exercised: the tests still run, by a linker that is not the one the recipe
# builds with.
#
# Then Clippy over every target, its warnings refused, as JayOS's check and
# jayos-moonlander's run it: Cargo.toml's [lints.clippy] puts every default
# lint at warn, and cargo exits 0 over a warning. It reads the rust-version
# Cargo.toml declares, so its incompatible_msrv lint names a call that version
# does not have, and it goes through the same link array as the tests, since
# it links the build scripts and the derive macro it runs. Then rustfmt's
# check against rustfmt.toml. Each is listed as not exercised where its tool
# is not installed, as the link is: a machine with cargo and no Clippy has
# not answered Clippy's question, and a release refuses that as it refuses a
# failure (docs/RELEASES.md).
if command -v cargo >/dev/null 2>&1; then
    link=()
    if ! command -v ld.mold >/dev/null 2>&1; then
        link=(RUSTFLAGS=)
        echo "  mold is not installed (pacman -S mold), so the tests link with Rust's own linker"
        SKIPPED+=("cargo test, linked with mold")
    fi
    run "cargo test" env "${link[@]}" cargo test --locked --quiet
    if cargo clippy --version >/dev/null 2>&1; then
        run "clippy" env "${link[@]}" cargo clippy --locked --all-targets -- -D warnings
    else
        echo "  cargo clippy is not installed"
        SKIPPED+=("clippy")
    fi
    if cargo fmt --version >/dev/null 2>&1; then
        run "rustfmt" cargo fmt --all --check
    else
        echo "  cargo fmt is not installed"
        SKIPPED+=("rustfmt")
    fi
else
    echo "  cargo is not installed"
    SKIPPED+=("cargo test" "clippy" "rustfmt")
fi

for suite in tests/shell/test-*.sh; do
    step "$suite"
    run "$suite" bash "$suite"
done

echo
if (( ${#FAILED[@]} )); then
    printf 'FAILED: %s\n' "${FAILED[@]}"
fi
if (( ${#SKIPPED[@]} )); then
    printf 'not exercised: %s\n' "${SKIPPED[@]}"
fi
if (( ${#FAILED[@]} )); then
    exit 1
elif (( ${#SKIPPED[@]} )); then
    exit 2
fi
echo "ok, nothing to fix"

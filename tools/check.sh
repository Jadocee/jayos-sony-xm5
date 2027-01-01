#!/usr/bin/env bash
#
# Everything this repository checks, in one run.
#
#   tools/check.sh
#
# Exit 0: everything ran and passed. 1: something failed. 2: nothing failed
# but something could not run -- no cargo, Clippy, rustfmt, ShellCheck or jq
# -- which is a different answer from "clean" and is reported as one. A check
# that examined nothing must not be counted as a check that found nothing.
#
# The same three statuses as jayos's suites, because jayos's installer runs
# its own copy of the contract check against this repository's output and
# reads them the same way.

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

# The files git knows of, tracked or not yet added, or every file in the
# tree outside a git checkout -- where `git ls-files` lists nothing, and a
# step over nothing would report clean having examined nothing.
#
# Untracked as well as tracked, minus what .gitignore names (target/, and
# makepkg's src/ and pkg/): tracked alone skipped every file not yet added, so
# a new script with a fault in it passed both steps below. A tracked file
# deleted from the work tree is listed too, and is passed over rather than
# reported, and so is a link, which is checked where it points.
known_files() {
    # "true", not merely exit 0: inside a .git directory it exits 0 and
    # prints "false", and ls-files there lists nothing.
    if [[ "$(git rev-parse --is-inside-work-tree 2>/dev/null)" == true ]]; then
        git ls-files --cached --others --exclude-standard
    else
        find . \( -path ./.git -o -path ./target -o -path ./packaging/arch/src -o -path ./packaging/arch/pkg \) -prune \
            -o -type f -print | sed 's|^\./||'
    fi
}

# The shell scripts among them: every `.sh`, and every other file whose
# first line is a sh or bash shebang, as JayOS's check_shellcheck draws the
# line. The recipe is not one: it has no shebang, its fields are variables
# only makepkg reads, and namcap is its linter; the syntax step below still
# parses it.
shell_scripts() {
    local path first
    while IFS= read -r path; do
        [[ -f "$path" && ! -L "$path" ]] || continue
        if [[ "$path" == *.sh ]]; then
            printf '%s\n' "$path"
            continue
        fi
        # At most a line's start: a binary has no newline to stop at.
        first=""
        IFS= read -r -n 128 first <"$path" 2>/dev/null
        [[ "$first" =~ ^\#![[:space:]]*/[^[:space:]]*/(env[[:space:]]+(-S[[:space:]]+)?)?(ba)?sh([[:space:]]|$) ]] \
            && printf '%s\n' "$path"
    done < <(known_files)
}

step "shell syntax"
syntax() {
    local f bad=0 n=0
    while IFS= read -r f; do
        n=$((n + 1))
        bash -n "$f" || { echo "  syntax error in $f"; bad=1; }
    done < <(shell_scripts; [[ -f packaging/arch/PKGBUILD ]] && echo packaging/arch/PKGBUILD)
    if (( n == 0 )); then
        echo "  no scripts found; this step examined nothing"
        return 2
    fi
    echo "  $n files parse"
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

# Every shell script, against ShellCheck at severity warning, with JayOS's
# own command for its scripts: -x and SCRIPTDIR, from the root, so that a
# `source` is followed both where its path is written from the script and
# where a `# shellcheck source=` directive names it.
#
# AT WARNING, because info and style are what ShellCheck itself files as a
# matter of taste, and a gate over taste is argued with rather than obeyed. A
# finding that is wrong for the code it is on is disabled on the line above
# that code, `# shellcheck disable=SCxxxx`, with the reason on the line above
# the directive. There is no .shellcheckrc: no rule is wrong everywhere here.
#
# WITHOUT DATAFLOW ANALYSIS, --extended-analysis=false, as JayOS runs it, for
# the memory JayOS measured it taking over large suites. 0.10 is the first
# ShellCheck to take the option, and 0.9 refuses it: a refusal, or a file it
# could not read, is a ShellCheck that could not check, which is not a pass.
# So is no ShellCheck at all: this step's subject is ShellCheck's answer, and
# without one it has examined nothing.
step "ShellCheck"
shellcheck_all() {
    local status
    local -a files=()
    if ! command -v shellcheck >/dev/null 2>&1; then
        echo "  no shellcheck, so no script was checked against it (pacman -S shellcheck)"
        return 2
    fi
    mapfile -t files < <(shell_scripts)
    if (( ${#files[@]} == 0 )); then
        echo "  no shell scripts found; this step examined nothing"
        return 2
    fi
    shellcheck -x -P SCRIPTDIR -S warning --extended-analysis=false -- "${files[@]}"
    status=$?
    case $status in
        0)  echo "  ShellCheck $(shellcheck --version | sed -n 's/^version: //p') finds nothing at warning or above in ${#files[@]} scripts" ;;
        1)  return 1 ;;
        *)  echo "  ShellCheck could not check (exit $status): 3 and 4 are an option it does not take, so 0.10 or later is wanted"
            return 2 ;;
    esac
}
run "ShellCheck" shellcheck_all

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

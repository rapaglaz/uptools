#!/usr/bin/env bash
# Smoke tests for uptools: CLI parsing, dispatch, dedup, config handling, completions.
# Every test runs against a throw-away copy of the repo with a fake module, so no real
# tool (brew, rustup, ...) is ever invoked. Compatible with bash >= 4.4.
#
# usage: tests/smoke.sh

set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export NO_COLOR=1

PASSED=0
FAILED=0
TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

# Result of the last run_uptools call
OUT="" ERR="" RC=0
SANDBOX="" CALL_LOG=""
CURRENT_TEST=""

# new_sandbox: copy the scripts into a fresh directory and add the fake module
new_sandbox() {
  SANDBOX="$(mktemp -d "$TMP_ROOT/sandbox.XXXXXX")"
  export UPTOOLS_HOME="$SANDBOX" # config lives in the sandbox, never in the real ~/.config
  cp "$REPO_DIR/uptools" "$REPO_DIR/core.sh" "$SANDBOX/"
  mkdir "$SANDBOX/modules"
  CALL_LOG="$SANDBOX/calls.log"
  : >"$CALL_LOG"
  cat >"$SANDBOX/modules/fake.sh" <<'EOF'
#!/usr/bin/env bash

fake_update() { echo "fake mode=$1 name=$2" >>"$CALL_LOG"; }
other_update() { echo "other mode=$1 name=$2" >>"$CALL_LOG"; }
broken_update() { handle_error "BROKEN" "boom"; }

register_tool "fake" "fake_update" "fake tool" "fk" "fkd:custom alias text"
register_tool "other" "other_update" "other tool"
register_tool "broken" "broken_update" "always fails"
EOF
}

# write_config <tool...>: one tool per line in the sandbox config
write_config() {
  printf '%s\n' "$@" >"$SANDBOX/config"
}

# new_module_sandbox: a sandbox with the real modules; every tool a test reaches must be a stub
new_module_sandbox() {
  new_sandbox
  cp "$REPO_DIR"/modules/*.sh "$SANDBOX/modules/"
  mkdir "$SANDBOX/bin"
}

# stub <command> <body>: put a fake command first in PATH; it logs its arguments, then runs body
stub() {
  # shellcheck disable=SC2016 # expands when the stub runs
  printf '#!/usr/bin/env bash\necho "%s $*" >>"$CALL_LOG"\n%s\n' "$1" "$2" >"$SANDBOX/bin/$1"
  chmod +x "$SANDBOX/bin/$1"
}

# run_uptools <args...>: run the sandboxed uptools, capture stdout, stderr and exit code
run_uptools() {
  OUT="$(PATH="$SANDBOX/bin:$PATH" SDKMAN_DIR="$SANDBOX/sdkman" CALL_LOG="$CALL_LOG" \
    "$BASH" "$SANDBOX/uptools" "$@" 2>"$SANDBOX/stderr" </dev/null)"
  RC=$?
  ERR="$(<"$SANDBOX/stderr")"
}

calls() { cat "$CALL_LOG"; }

test_case() { CURRENT_TEST="$1"; }

pass() { PASSED=$((PASSED + 1)); }

fail() {
  FAILED=$((FAILED + 1))
  printf 'FAIL: %s\n      %s\n' "$CURRENT_TEST" "$1"
  printf '      rc=%s\n      stdout: %s\n      stderr: %s\n      calls: %s\n' \
    "$RC" "$OUT" "$ERR" "$(calls | tr '\n' '|')"
}

# assert_rc <expected>
assert_rc() { if [[ "$RC" == "$1" ]]; then pass; else fail "expected exit code $1"; fi; }

# assert_contains <haystack> <needle>
assert_contains() { if [[ "$1" == *"$2"* ]]; then pass; else fail "expected to find: $2"; fi; }

# assert_not_contains <haystack> <needle>
assert_not_contains() { if [[ "$1" != *"$2"* ]]; then pass; else fail "expected NOT to find: $2"; fi; }

# assert_calls <expected log, lines separated by newlines; empty for no calls>
assert_calls() {
  if [[ "$(calls)" == "$1" ]]; then pass; else fail "expected calls: $(printf '%s' "$1" | tr '\n' '|')"; fi
}

# --- help and completion ---

test_case "help lists tools and aliases, exits 0"
new_sandbox
run_uptools --help
assert_rc 0
assert_contains "$OUT" "Usage:"
assert_contains "$OUT" "fake tool"
assert_contains "$OUT" "fake tool (alias for fake)"
assert_contains "$OUT" "custom alias text"
# In fish >| is a pipe, so its install command must use a plain >
assert_contains "$OUT" "uptools completion fish > ~/.config/fish/completions/uptools.fish"

test_case "help is plain when NO_COLOR is set"
new_sandbox
run_uptools --help
assert_not_contains "$OUT" $'\033'

test_case "--complete-tools prints the config tools and their aliases, tab separated"
new_sandbox
write_config fake
run_uptools --complete-tools
assert_rc 0
assert_contains "$OUT" $'fake\tfake tool'
assert_contains "$OUT" $'fk\tfake tool (alias for fake)'
assert_contains "$OUT" $'fkd\tcustom alias text'
assert_not_contains "$OUT" "other"

test_case "--complete-tools resolves an alias listed in the config"
new_sandbox
write_config fk
run_uptools --complete-tools
assert_contains "$OUT" $'fake\tfake tool'

test_case "--complete-tools prints nothing without a config"
new_sandbox
run_uptools --complete-tools
assert_rc 0
assert_not_contains "$OUT" "fake"

for shell in zsh fish bash; do
  test_case "completion $shell prints a script"
  new_sandbox
  run_uptools completion "$shell"
  assert_rc 0
  assert_contains "$OUT" "uptools"
done

test_case "bash completion script is syntactically valid"
new_sandbox
run_uptools completion bash
printf '%s\n' "$OUT" >"$SANDBOX/completion.bash"
"$BASH" -n "$SANDBOX/completion.bash" 2>"$SANDBOX/stderr"
RC=$?
ERR="$(<"$SANDBOX/stderr")"
assert_rc 0

# complete_bash <word...>: OUT gets the candidates of the last word, each between spaces
complete_bash() {
  OUT="$(
    # shellcheck disable=SC2329 # called by _uptools_complete
    uptools() { "$BASH" "$SANDBOX/uptools" "$@"; }
    # shellcheck source=/dev/null
    source "$SANDBOX/completion.bash"
    # shellcheck disable=SC2034 # read by _uptools_complete
    COMP_WORDS=("$@") COMP_CWORD=$(($# - 1))
    _uptools_complete
    printf ' %s ' "${COMPREPLY[@]}"
  )"
}

test_case "bash completion offers keywords only until one of them is used"
new_sandbox
write_config fake other
run_uptools completion bash
printf '%s\n' "$OUT" >"$SANDBOX/completion.bash"
complete_bash uptools ""
for keyword in check update up show completion; do assert_contains "$OUT" " $keyword "; done
complete_bash uptools --skip fake ""
for keyword in check update up show completion; do assert_contains "$OUT" " $keyword "; done
complete_bash uptools check fake ""
assert_contains "$OUT" " other "
assert_contains "$OUT" " --skip "
for keyword in check update up show completion; do assert_not_contains "$OUT" " $keyword "; done

test_case "completion with an unknown shell exits 2"
new_sandbox
run_uptools completion powershell
assert_rc 2
assert_contains "$ERR" "Usage: uptools completion"

# --- argument errors ---

test_case "bare word without keyword exits 2"
new_sandbox
run_uptools fake
assert_rc 2
assert_contains "$ERR" "Unexpected argument: fake"

test_case "unknown option exits 2"
new_sandbox
run_uptools --nope
assert_rc 2
assert_contains "$ERR" "Unknown option: --nope"

test_case "removed flags are rejected"
new_sandbox
run_uptools -u
assert_rc 2

test_case "show takes no arguments"
new_sandbox
run_uptools show fake
assert_rc 2
assert_contains "$ERR" "show takes no arguments"

# --- dispatch ---

test_case "update <names> runs the tool in update mode"
new_sandbox
run_uptools update fake
assert_rc 0
assert_calls "fake mode=update name=fake"

test_case "check <names> runs the tool in check mode"
new_sandbox
run_uptools check fake
assert_rc 0
assert_calls "fake mode=check name=fake"

test_case "up <names> is the same as update <names>"
new_sandbox
run_uptools up fake
assert_rc 0
assert_calls "fake mode=update name=fake"

test_case "alias is passed to the handler as typed"
new_sandbox
run_uptools check fk
assert_rc 0
assert_calls "fake mode=check name=fk"

test_case "comma and space separated lists are equivalent"
new_sandbox
run_uptools check fake,other
assert_rc 0
assert_calls $'fake mode=check name=fake\nother mode=check name=other'

test_case "space separated names work too"
new_sandbox
run_uptools check other fake
assert_rc 0
assert_calls $'other mode=check name=other\nfake mode=check name=fake'

test_case "dedup keeps the first requested name"
new_sandbox
run_uptools check fk,fake
assert_rc 0
assert_calls "fake mode=check name=fk"

test_case "--skip removes tools, aliases included"
new_sandbox
run_uptools check fake,other --skip fk
assert_rc 0
assert_calls "other mode=check name=other"

test_case "unknown tool warns and exits 1"
new_sandbox
run_uptools check nope
assert_rc 1
assert_contains "$ERR" "Unknown tool: 'nope'"

test_case "unknown tool does not stop the others"
new_sandbox
run_uptools check nope,fake
assert_rc 1
assert_calls "fake mode=check name=fake"

test_case "a failing handler makes the exit code 1"
new_sandbox
run_uptools check broken,fake
assert_rc 1
assert_contains "$ERR" "BROKEN"
assert_calls "fake mode=check name=fake"

test_case "target was removed and gives a clear error"
new_sandbox
run_uptools target fake
assert_rc 2
assert_contains "$ERR" "target was removed"
assert_calls ""

test_case "an empty name list runs nothing and does not fall back to config"
new_sandbox
write_config fake
run_uptools check ""
assert_rc 0
assert_contains "$ERR" "No tools selected"
assert_calls ""

test_case "check and update cannot be combined"
for args in "check fake update other" "update fake check other" "check update" "up check fake"; do
  new_sandbox
  write_config fake
  # shellcheck disable=SC2086 # split into words on purpose
  run_uptools $args
  assert_rc 2
  assert_contains "$ERR" "check and update cannot be combined"
  assert_calls ""
done

test_case "show cannot be combined with check or update"
for args in "show update fake" "show check" "update fake show"; do
  new_sandbox
  # shellcheck disable=SC2086 # split into words on purpose
  run_uptools $args
  assert_rc 2
  assert_contains "$ERR" "show cannot be combined with check or update"
  assert_calls ""
done

test_case "an unknown name after --skip stops the run"
new_sandbox
run_uptools update fake,other -s ohter
assert_rc 2
assert_contains "$ERR" "Unknown tool after --skip: 'ohter'"
assert_calls ""

test_case "uptools starts through a relative symlink from any directory"
new_sandbox
mkdir "$SANDBOX/links"
ln -s ../uptools "$SANDBOX/links/uptools"
OUT="$(cd / && CALL_LOG="$CALL_LOG" "$BASH" "$SANDBOX/links/uptools" check fake 2>"$SANDBOX/stderr")"
RC=$?
ERR="$(<"$SANDBOX/stderr")"
assert_rc 0
assert_calls "fake mode=check name=fake"

# --- config ---

test_case "bare uptools prints the help and runs nothing"
new_sandbox
write_config fake
run_uptools
assert_rc 0
assert_contains "$OUT" "Usage:"
assert_calls ""

test_case "-s takes a comma separated list and stops at the next keyword"
new_sandbox
run_uptools -s fake,other check fk
assert_rc 0
assert_calls ""

test_case "the skip word is no longer a keyword"
new_sandbox
run_uptools check skip other
assert_rc 1
assert_contains "$ERR" "Unknown tool: 'skip'"

test_case "-s alone prints the help and runs nothing"
new_sandbox
write_config fake other
run_uptools -s other
assert_rc 0
assert_contains "$OUT" "Usage:"
assert_calls ""

test_case "check runs only the tools in config"
new_sandbox
write_config fake
run_uptools check
assert_rc 0
assert_calls "fake mode=check name=fake"

test_case "bare update runs config tools in update mode"
new_sandbox
write_config fake
run_uptools update
assert_rc 0
assert_calls "fake mode=update name=fake"

test_case "up without names runs config tools in update mode"
new_sandbox
write_config fake
run_uptools up
assert_rc 0
assert_calls "fake mode=update name=fake"

test_case "config ignores comments and blank lines"
new_sandbox
printf '# comment\n\n  other  \n# fake\n' >"$SANDBOX/config"
run_uptools check
assert_rc 0
assert_calls "other mode=check name=other"

test_case "config accepts a comment after a name"
new_sandbox
printf 'fake # mine\nother# too\n' >"$SANDBOX/config"
run_uptools check
assert_rc 0
assert_calls $'fake mode=check name=fake\nother mode=check name=other'
run_uptools --complete-tools
assert_contains "$OUT" $'other\tother tool'

test_case "output has no colors when stdout is not a terminal"
new_sandbox
OUT="$(env -u NO_COLOR "$BASH" "$SANDBOX/uptools" show 2>"$SANDBOX/stderr")"
RC=$?
ERR="$(<"$SANDBOX/stderr")"
assert_rc 0
assert_not_contains "$OUT" $'\033'

test_case "config accepts aliases"
new_sandbox
write_config fk
run_uptools check
assert_rc 0
assert_calls "fake mode=check name=fk"

test_case "-s applies to the config"
new_sandbox
write_config fake other
run_uptools check -s other
assert_rc 0
assert_calls "fake mode=check name=fake"

test_case "check <names> ignores the config"
new_sandbox
write_config fake
run_uptools check other
assert_rc 0
assert_calls "other mode=check name=other"

test_case "missing config prints a hint and runs nothing"
new_sandbox
run_uptools check
assert_rc 0
assert_contains "$ERR" "No config file"
assert_calls ""

test_case "config is read from XDG_CONFIG_HOME when UPTOOLS_HOME is unset"
new_sandbox
mkdir -p "$SANDBOX/xdg/uptools"
printf 'fake\n' >"$SANDBOX/xdg/uptools/config"
OUT="$(env -u UPTOOLS_HOME XDG_CONFIG_HOME="$SANDBOX/xdg" CALL_LOG="$CALL_LOG" "$BASH" "$SANDBOX/uptools" check 2>"$SANDBOX/stderr")"
RC=$?
assert_rc 0
assert_calls "fake mode=check name=fake"

test_case "unknown tool in config exits 1"
new_sandbox
write_config nope fake
run_uptools check
assert_rc 1
assert_contains "$ERR" "Unknown tool: 'nope'"
assert_calls "fake mode=check name=fake"

# --- show ---

test_case "show lists config and installed state"
new_sandbox
write_config fake
run_uptools show
assert_rc 0
assert_contains "$OUT" "NAME"
assert_contains "$OUT" "fake tool"
assert_contains "$OUT" "other tool"
assert_calls ""

# --- registry ---

for reserved in check update up target show completion help; do
  test_case "register_tool rejects the reserved name '$reserved'"
  new_sandbox
  printf 'register_tool "%s" "fake_update" "reserved"\n' "$reserved" >"$SANDBOX/modules/reserved.sh"
  run_uptools --help
  assert_contains "$ERR" "'$reserved' is a reserved name"
done

test_case "register_tool rejects a reserved alias"
new_sandbox
printf 'register_tool "fine" "fake_update" "ok" "show"\n' >"$SANDBOX/modules/reserved.sh"
run_uptools --help
assert_contains "$ERR" "'show' is a reserved name"

# --- real modules ---

test_case "real modules all load without errors"
SANDBOX="$TMP_ROOT/real"
mkdir "$SANDBOX"
export UPTOOLS_HOME="$SANDBOX"
cp -R "$REPO_DIR/uptools" "$REPO_DIR/core.sh" "$REPO_DIR/modules" "$SANDBOX/"
CALL_LOG="$SANDBOX/calls.log"
: >"$CALL_LOG"
for module_file in "$REPO_DIR"/modules/*.sh; do basename "$module_file" .sh; done >"$SANDBOX/config"
run_uptools --complete-tools
assert_rc 0
assert_calls ""
if [[ -z "$ERR" ]]; then pass; else fail "modules wrote to stderr"; fi
if [[ "$(printf '%s\n' "$OUT" | wc -l)" -ge "$(find "$REPO_DIR/modules" -name '*.sh' | wc -l)" ]]; then
  pass
else
  fail "fewer registered tools than module files"
fi

# --- module behavior (stubbed tools) ---

# A minimal SDKMAN whose upgrade prompts like the real one: an empty answer means yes
write_sdkman() {
  mkdir -p "$SANDBOX/sdkman/bin"
  cat >"$SANDBOX/sdkman/bin/sdkman-init.sh" <<'EOF'
__sdkman_echo_confirm() { echo -n "$1"; }
__sdk_install() { echo "sdk install $1" >>"$CALL_LOG"; }
sdkman_selfupdate_feature="${SDK_SELFUPDATE:-true}"
sdk() {
  if [[ "$1" != upgrade ]]; then
    echo "sdk $1" >>"$CALL_LOG"
    return 0
  fi
  local answer=""
  echo "java (local: 21; default: 25)"
  if [[ "${SDK_AUTO_ANSWER:-}" != true ]]; then
    __sdkman_echo_confirm "Use prescribed default version(s)? (Y/n): "
    read -r answer
  fi
  if [[ -z "$answer" || "$answer" == [yY] ]]; then __sdk_install java; fi
}
EOF
}

test_case "sdkman check lists updates and installs nothing"
new_module_sandbox
write_sdkman
run_uptools check sdkman
assert_rc 0
assert_contains "$OUT" "java (local: 21; default: 25)"
assert_not_contains "$OUT" "(Y/n)"
assert_calls ""

test_case "sdkman check installs nothing with sdkman_auto_answer either"
new_module_sandbox
write_sdkman
SDK_AUTO_ANSWER=true run_uptools check sdkman
assert_rc 0
assert_calls ""

test_case "sdkman update upgrades the SDKs, then SDKMAN itself"
new_module_sandbox
write_sdkman
run_uptools update sdkman
assert_rc 0
assert_calls $'sdk update\nsdk install java\nsdk selfupdate'

test_case "sdkman update respects a disabled selfupdate"
new_module_sandbox
write_sdkman
SDK_SELFUPDATE=false run_uptools update sdkman
assert_rc 0
assert_calls $'sdk update\nsdk install java'

test_case "haskell-tools with an empty list runs nothing"
new_module_sandbox
cp "$REPO_DIR/examples/haskell-tools.example" "$SANDBOX/haskell-tools"
stub cabal ""
stub curl ""
run_uptools update haskell-tools
assert_rc 0
assert_calls ""

test_case "haskell-tools refreshes the index before installing a missing tool"
new_module_sandbox
echo "uptools-no-such-tool" >"$SANDBOX/haskell-tools"
stub cabal ""
run_uptools update haskell-tools
assert_rc 0
assert_calls $'cabal update\ncabal install uptools-no-such-tool --overwrite-policy=always'

test_case "haskell-tools fails when Hackage is unreachable"
new_module_sandbox
echo "hs-stub" >"$SANDBOX/haskell-tools"
stub hs-stub 'echo "hs-stub 1.0"'
stub cabal ""
stub curl "exit 6"
run_uptools update haskell-tools
assert_rc 1
assert_contains "$ERR" "hs-stub"

test_case "haskell-tools accepts package:binary when the names differ"
new_module_sandbox
echo "HsStub:hs-stub # comment" >"$SANDBOX/haskell-tools"
stub hs-stub 'echo "hs-stub 1.0"'
stub cabal ""
stub curl 'echo "{\"normal-version\":[\"1.1\",\"1.0\"]}"'
run_uptools update haskell-tools
assert_rc 0
assert_contains "$OUT" "HsStub 1.0 -> 1.1"
assert_contains "$(calls)" "/package/HsStub/preferred.json"
assert_contains "$(calls)" "cabal install HsStub --overwrite-policy=always"

# cargo reports mycrate 2.0.0 as installed
stub_cargo() {
  stub cargo 'if [[ "$*" == "install --list" ]]; then echo "mycrate v2.0.0:"; fi'
  echo "mycrate" >"$SANDBOX/rust-tools"
}

test_case "rust-tools compares with the highest version, not the last published one"
new_module_sandbox
stub_cargo
stub curl 'printf "{\"vers\":\"%s\",\"yanked\":false}\n" 1.9.0 1.10.0 2.0.0 1.2.9'
run_uptools update rust-tools
assert_rc 0
assert_contains "$OUT" "mycrate 2.0.0"
assert_not_contains "$OUT" "->"
assert_not_contains "$(calls)" "cargo install mycrate"

test_case "rust-tools fails when crates.io is unreachable"
new_module_sandbox
stub_cargo
stub curl "exit 6"
run_uptools update rust-tools
assert_rc 1
assert_contains "$ERR" "mycrate"

test_case "homebrew keeps warnings out of the package lists"
new_module_sandbox
stub jq ""
# shellcheck disable=SC2016 # expands when the stub runs
stub brew 'if [[ "$1" == outdated ]]; then
  echo "Warning: deprecated tap" >&2
  if [[ "$2" == --formula ]]; then echo wget; fi
fi'
run_uptools check brew
assert_rc 0
assert_contains "$OUT" "wget"
assert_not_contains "$OUT" "Warning"
assert_not_contains "$OUT" "Casks to upgrade"
assert_contains "$ERR" "Warning: deprecated tap"

test_case "homebrew fails when both upgrade and outdated fail"
new_module_sandbox
# shellcheck disable=SC2016 # expands when the stub runs
stub brew 'if [[ "$1" != update ]]; then exit 1; fi'
run_uptools update brew
assert_rc 1

test_case "homebrew shows why brew update failed"
new_module_sandbox
stub brew 'echo "fatal: the reason" >&2; exit 1'
run_uptools check brew
assert_rc 1
assert_contains "$ERR" "fatal: the reason"

test_case "rustup check: 100 means updates are available, other codes are errors"
for codes in "0 0" "100 0" "1 1"; do
  new_module_sandbox
  stub rustup "exit ${codes% *}"
  run_uptools check rustup
  assert_rc "${codes#* }"
done

# Calls the helper directly: a full update would run the real /usr/local/bin/update-container.sh
test_case "container detects the running service by its launchd label"
for label in com.apple.container.apiserver:0 com.apple.containermanagerd:1; do
  new_module_sandbox
  stub launchctl "printf '640\t0\t%s\n' '${label%:*}'"
  OUT="$(
    export CALL_LOG PATH="$SANDBOX/bin:$PATH"
    # shellcheck disable=SC2329 # called by the module
    register_tool() { :; }
    # shellcheck source=/dev/null
    source "$SANDBOX/modules/container.sh"
    _container_running 2>&1
  )"
  RC=$?
  ERR=""
  assert_rc "${label#*:}"
done

# android_new <installed> <available>: packages offered for these space separated package lists
android_new() {
  local listing
  # shellcheck disable=SC2086 # split into words on purpose
  listing="$(printf 'Installed packages:\n' && printf '  %s 1\n' $1 && printf 'Available packages:\n' && printf '  %s 1\n' $2)"
  OUT="$(
    # shellcheck disable=SC2329 # called by the module
    register_tool() { :; }
    # shellcheck source=/dev/null
    source "$SANDBOX/modules/android.sh"
    _android_new_packages "$listing" 2>&1
  )"
  RC=$? ERR=""
}

test_case "android offers newer packages only"
new_module_sandbox
image="google_apis/arm64-v8a"
android_new "platforms/android-35 build-tools/35.0.1 system-images/android-35/$image" \
  "platforms/android-9 platforms/android-36 build-tools/36.0.0 system-images/android-36/$image system-images/android-36/other/x86"
if [[ "$OUT" == "build-tools/36.0.0
platforms/android-36
system-images/android-36/$image" ]]; then pass; else fail "wrong packages"; fi

test_case "android never offers a package older than the installed one"
new_module_sandbox
android_new "platforms/android-36 build-tools/36.0.0 system-images/android-36/$image" \
  "platforms/android-35 build-tools/35.0.1 system-images/android-35/$image"
if [[ -z "$OUT" ]]; then pass; else fail "expected no packages"; fi

# --- install.sh ---

# run_install <args...>: run a copy of install.sh with its own home directory
run_install() {
  cp -R "$REPO_DIR/install.sh" "$REPO_DIR/examples" "$SANDBOX/"
  OUT="$(HOME="$SANDBOX/home" UPTOOLS_HOME="$SANDBOX/state" "$BASH" "$SANDBOX/install.sh" "$@" 2>"$SANDBOX/stderr")"
  RC=$?
  ERR="$(<"$SANDBOX/stderr")"
}

test_case "install links the script and creates config; a second run succeeds"
new_sandbox
run_install
assert_rc 0
run_install
assert_rc 0
if [[ -L "$SANDBOX/home/.local/bin/uptools" && -f "$SANDBOX/state/config" ]]; then pass; else fail "not installed"; fi

test_case "install does not overwrite a file that is not a symlink"
new_sandbox
mkdir -p "$SANDBOX/home/.local/bin"
echo mine >"$SANDBOX/home/.local/bin/uptools"
run_install --dry-run
assert_rc 0
assert_contains "$OUT" "is not a symlink"
run_install
assert_rc 1
assert_contains "$ERR" "is not a symlink"
if [[ "$(<"$SANDBOX/home/.local/bin/uptools")" == mine ]]; then pass; else fail "file was overwritten"; fi

printf '\n%s passed, %s failed (bash %s)\n' "$PASSED" "$FAILED" "$BASH_VERSION"
[[ "$FAILED" -eq 0 ]]

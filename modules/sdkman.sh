#!/usr/bin/env bash

sdkman_update() {
  local mode="${1:-check}"
  local sdkman_init="${SDKMAN_DIR:-$HOME/.sdkman}/bin/sdkman-init.sh"
  # SDKMAN is not a binary — it is a shell function loaded by its init script.
  # If the init script is missing, SDKMAN is not installed.
  if [[ ! -f "$sdkman_init" ]]; then
    echo -e "\n${YELLOW}[ SKIP ] SDKMAN!${RESET}: not installed, skipping"
    return 0
  fi
  print_section "SDKMAN!"
  # SDKMAN's scripts reference variables that may be unset (e.g. $2, ZSH_VERSION).
  # A subshell isolates set+u so the parent's strict mode is never disrupted.
  local _sdk_exit
  (
    set +u
    # shellcheck source=/dev/null
    source "$sdkman_init"
    if [[ "$mode" == "update" ]]; then
      # Refresh the candidate list and upgrade all installed SDKs. SDKMAN itself comes last: it
      # replaces the scripts that are loaded here. The feature is off when a package manager
      # (e.g. Homebrew) owns SDKMAN; sdk selfupdate is an invalid command then.
      sdk update && sdk upgrade &&
        { [[ "${sdkman_selfupdate_feature:-}" != true ]] || sdk selfupdate; }
    else
      # SDKMAN has no check-only mode: sdk upgrade lists outdated candidates, then asks whether
      # to install them. Enter, a closed stdin and sdkman_auto_answer=true all mean yes, so answer
      # "n" and replace the functions that prompt and install (only inside this subshell).
      # shellcheck disable=SC2329 # called by sdk upgrade
      __sdkman_echo_confirm() { :; }
      # shellcheck disable=SC2329 # called by sdk upgrade
      __sdk_install() { :; }
      sdk upgrade <<<"n"
    fi
  )
  _sdk_exit=$?
  ((_sdk_exit != 0)) && handle_error "SDKMAN!" "sdk command failed (exit ${_sdk_exit})"
}

# Used by "uptools show"; SDKMAN is a shell function, not a binary in PATH
sdkman_installed() {
  [[ -f "${SDKMAN_DIR:-$HOME/.sdkman}/bin/sdkman-init.sh" ]]
}

register_tool "sdkman" "sdkman_update" "update SDKMAN! and managed SDKs"

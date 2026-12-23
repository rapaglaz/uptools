#!/usr/bin/env bash

rustup_update() {
  local mode="${1:-check}"
  if command_exists "rustup" "Rustup"; then
    print_section "Rustup"
    if [[ "$mode" == "update" ]]; then
      run_with_check "RUSTUP" rustup update
    else
      # Exit status 100 means that updates are available; anything else but 0 is an error
      local rc=0
      rustup check || rc=$?
      if ((rc != 0 && rc != 100)); then
        handle_error "RUSTUP" "Command failed: rustup check (exit ${rc})"
      fi
    fi
  fi
}

register_tool "rustup" "rustup_update" "update Rust toolchains via rustup"

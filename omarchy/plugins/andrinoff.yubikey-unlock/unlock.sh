#!/bin/bash
# Types the 1Password password from pass into the locked 1Password window at $1.
# Runs from Service.qml, which shows the PIN card whenever the pinentry asks.

set -euo pipefail

address=$1
[[ $address =~ ^0x[0-9a-fA-F]+$ ]] || exit 1
entry=${YUBIKEY_UNLOCK_ENTRY:-1password}

if ! gpg --card-status >/dev/null 2>&1; then
  notify-send -a 1Password "Insert your YubiKey" "Plug it in, then focus 1Password again."
  exit 1
fi

errors=$(mktemp)
trap 'rm -f "$errors"' EXIT
if ! password=$(PINENTRY_USER_DATA=omarchy pass show "$entry" 2>"$errors" | sed -n 1p) || [[ -z $password ]]; then
  if grep -q "Bad PIN" "$errors"; then
    tries=$(gpg --card-status 2>/dev/null | awk '/PIN retry counter/ {print $5}')
    notify-send -u critical -a 1Password "Wrong YubiKey PIN" "${tries:-?} tries left before the YubiKey locks. Use the YubiKey PIN, not your 1Password password."
  elif ! grep -q "Operation cancelled" "$errors"; then
    notify-send -a 1Password "1Password stayed locked" "$(grep -v '^$' "$errors" | tail -n1)"
  fi
  exit 1
fi

hyprctl dispatch "hl.dsp.focus({window = hl.get_window(\"address:$address\")})" >/dev/null
sleep 0.2

# Only type into 1Password, and only while it still shows its lock screen.
active=$(hyprctl activewindow -j)
[[ $(jq -r .address <<<"$active") == "$address" ]] || exit 1
[[ $(jq -r .title <<<"$active") == "Lock Screen"* ]] || exit 1

printf '%s' "$password" | wtype -
wtype -k Return

#!/bin/zsh
exec python3 -B "${0:A:h}/scripts/audit_inventory.py" --update-summary "$@"

#!/bin/sh
set -eu

LOG="/config/waterboiler_logs/esp32.log"

# Exit if the log file does not exist
[ -f "$LOG" ] || exit 0

# Calculate the seven-day cutoff
CUTOFF=$(date -d "@$(($(date +%s) - 604800))" '+%Y-%m-%d | %H:%M:%S')

# Create a temporary file
TEMP=$(mktemp "${LOG}.XXXXXX")
trap 'rm -f "$TEMP"' EXIT

# Retain only entries within the last seven days
awk -v cutoff="$CUTOFF" '
    /^[0-9][0-9][0-9][0-9]-/ {
        keep = (substr($0, 1, 21) >= cutoff)
    }
    keep { print }
' "$LOG" > "$TEMP"

# Replace the contents of the existing log file
cat "$TEMP" > "$LOG"

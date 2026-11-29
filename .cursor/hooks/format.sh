#!/bin/bash
# Auto-format hook for Cursor
# Formats code after file edits based on file type

set -e

# Get the file path from stdin (Cursor passes file path)
FILE_PATH="${1:-}"

if [ -z "$FILE_PATH" ]; then
    echo "No file path provided"
    exit 0
fi

# Skip if file doesn't exist
if [ ! -f "$FILE_PATH" ]; then
    exit 0
fi

# Get file extension
EXT="${FILE_PATH##*.}"
BASENAME=$(basename "$FILE_PATH")

# Skip auto-generated files
if [[ "$BASENAME" == *.gen.dart ]] || [[ "$BASENAME" == *.g.dart ]]; then
    exit 0
fi

# Format based on file type
case "$EXT" in
    dart)
        # Dart files in app/
        if [[ "$FILE_PATH" == app/* ]]; then
            if command -v dart &> /dev/null; then
                echo "Formatting Dart: $FILE_PATH"
                dart format --line-length 120 "$FILE_PATH" 2>/dev/null || true
            fi
        fi
        ;;
esac

exit 0

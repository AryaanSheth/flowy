sparkle_build_version() {
  local major minor patch
  if ! [[ "$1" =~ '^(0|[1-9][0-9]{0,3})[.](0|[1-9][0-9]?)[.](0|[1-9][0-9]?)$' ]]; then
    echo "Invalid or overlapping package version: $1" >&2
    return 2
  fi
  IFS=. read -r major minor patch <<< "$1"
  printf '%d' "$((major * 10000 + minor * 100 + patch))"
}

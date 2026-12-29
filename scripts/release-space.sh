# shellcheck shell=bash
# Disk space for scripts/release.sh; source it, then call the functions with the repository root.

# require_free_space refuses to start a release that could fill the disk: one took 8 GB (1.18.0).
require_free_space() {
  local root="$1" need="${AGTERM_RELEASE_FREE_GB:-15}" free
  free=$(($(df -Pk "$root" | awk 'NR==2 {print $4}') / 1048576))
  [ "$free" -ge "$need" ] && return
  echo "release needs $need GB of free disk space, and only $free GB is free" >&2
  echo "free some space, or set AGTERM_RELEASE_FREE_GB to a lower number" >&2
  return 1
}

# clean_release deletes what building version $2 left. It keeps the DMG and server packages of $2 and of the version
# before it, and the downloaded Swift SDK. A folder a program still runs from stays.
clean_release() {
  local root="${1:?}" version="${2:?}" dir old
  for dir in build/DerivedData agtermCore/.build; do
    if pgrep -f "$root/$dir/" >/dev/null; then
      echo "==> kept $dir: a program is running from it"
    else
      rm -rf "${root:?}/$dir"
    fi
  done
  rm -rf "${root:?}/build/server/aarch64" "${root:?}/build/server/x86_64" "${root:?}/build/linux"
  for old in $(older_releases "$root" "$version" | sed '$d'); do
    rm -f "$root/build/rydlouka-$old.dmg" "$root/build/server/agterm-server-$old-linux-"{aarch64,x86_64}.tar.gz{,.sha256}
  done
}

# older_releases prints the versions before $2 that build/ holds a DMG or a server package of, oldest first.
older_releases() {
  { find "$1/build" "$1/build/server" -maxdepth 1 -type f 2>/dev/null || true; } |
    sed -nE 's#.*/(rydlouka|agterm-server)-([0-9]+\.[0-9]+\.[0-9]+)(\.dmg|-linux-.*)$#\2#p' |
    { cat; echo "$2"; } | sort -uV | awk -v new="$2" '$0 == new {exit} {print}'
}

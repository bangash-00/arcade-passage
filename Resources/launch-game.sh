#!/bin/sh
set -eu
set -o pipefail

resources=$1
runtime=$(cd "$2" && pwd -P)
storage=$(cd "$3" && pwd -P)
game_root=$4
target=$5
force_d3d11=$6
support=$(cd "$7" && pwd -P)
wine="$runtime/Wine Staging.app/Contents/Resources/wine/bin/wine"
prefix="$storage/prefix"
temp="$storage/temp"
profile_home="$storage/home"

launch_game() {
  mkdir -p "$temp" "$profile_home"
  run_runtime() {
    /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin \
      "HOME=$profile_home" "TMPDIR=$temp/" "WINEPREFIX=$prefix" ROSETTA_ADVERTISE_AVX=1 \
      WINEDEBUG=-all,err+all DXVK_LOG_LEVEL=warn DXVK_LOG_PATH=none MVK_CONFIG_LOG_LEVEL=2 \
      WINEDLLOVERRIDES='winemenubuilder.exe=d;mscoree,mshtml=d;dxgi,d3d11,d3d10core=b' \
      /usr/bin/sandbox-exec \
      -D "RUNTIME=$runtime" -D "STORAGE=$storage" -D "SUPPORT=$support" \
      -D "WINE_SOCKET=/private/tmp/.wine-$(/usr/bin/id -u)" \
      -D "USER_DIR=${HOME:?}" -D "GAME_DIR=$game_root" \
      -f "$resources/game.sb" "$@"
  }

  if [ ! -f "$storage/prefix-ready" ]; then
    printf '%s\n' "Setting up this game's Wine profile."
    run_runtime "$wine" wineboot --init
    run_runtime "$(dirname "$wine")/wineserver" -w
    if [ ! -f "$prefix/system.reg" ]; then
      printf '%s\n' "Wine did not finish preparing the profile." >&2
      exit 1
    fi
    touch "$storage/prefix-ready"
  fi

  mapped_folder=$(cd "$prefix/dosdevices/d:" 2>/dev/null && pwd -P) || mapped_folder=
  if [ "$mapped_folder" != "$game_root" ]; then
    ln -sfn "$game_root" "$prefix/dosdevices/d:"
  fi
  cd "$(dirname "$target")"
  relative_exe=${target#"${game_root%/}"/}
  windows_exe=$(/usr/bin/printf '%s' "$relative_exe" | /usr/bin/tr '/' '\\')
  set -- "D:\\$windows_exe"
  if [ "$force_d3d11" = "yes" ]; then
    set -- "$@" -force-d3d11 -screen-fullscreen 0 -screen-width 1280 -screen-height 720 \
      -logFile -
  fi

  printf 'Launching %s\n' "$windows_exe"
  exit_code=0
  run_runtime "$wine" "$@" || exit_code=$?
  run_runtime "$(dirname "$wine")/wineserver" -w || true
  printf 'Wine exited with status %s.\n' "$exit_code"
  return "$exit_code"
}

# Keep at most 256 KiB from the current run and drain the pipe until Wine exits.
launch_game 2>&1 | {
  /bin/dd bs=4096 count=64 of="$storage/launcher.log" status=none
  /bin/cat > /dev/null
}

#!/bin/bash
# Install one signed build. Keep Launch Services changes specific to InkRelay.
set -euo pipefail

registrar=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

verify_app() {
    local app=$1
    [[ -d "$app" && ! -L "$app" && -x "$app/Contents/MacOS/InkRelay" ]] &&
        [[ $(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist") == io.github.idejon.InkRelay ]] &&
        [[ -z $(find "$app" -type l -print -quit) ]] &&
        codesign --verify "$app"
}

unregister_app() {
    # Unregister before moving a bundle. Already absent entries can return -10814.
    "$registrar" -u "$1" >/dev/null 2>&1 || true
}

refresh_registration() {
    local app=$1 old
    verify_app "$app" || { echo "Cannot verify $app" >&2; return 1; }
    # Only revisit explicit, retired paths. Never delete another installation.
    while IFS= read -r old; do
        [[ -n "$old" ]] || continue
        [[ "$old" == /* ]] || old="$PWD/$old"
        if [[ -d "$old" ]]; then old=$(cd "$old" && pwd -P); fi
        if [[ ! -e "$old/InkRelay.app" && ! -L "$old/InkRelay.app" ]]; then
            unregister_app "$old/InkRelay.app"
        fi
    done < <(git config --local --get-all inkrelay.previousDirectory || true)

    local registered=true
    "$registrar" -f "$app" || registered=false
    # Spotlight can still accept an import when Launch Services is unavailable.
    mdimport "$app" || echo "Spotlight could not index $app yet." >&2
    if [[ "$registered" != true ]]; then
        echo "Registration unavailable. Run scripts/refresh-spotlight.command from Finder." >&2
        return 1
    fi
    echo "Refreshed InkRelay registration."
}

install_app() (
    set -e
    # EXIT runs after function locals unwind. Keep rollback state in the subshell.
    build=$1 destination=$2
    verify_app "$build" || { echo "Invalid build: $build" >&2; exit 1; }
    version=$(plutil -extract CFBundleVersion raw "$build/Contents/Info.plist")
    [[ "$version" =~ ^[0-9]+$ ]] || exit 1
    if [[ -e "$destination" || -L "$destination" ]]; then
        if [[ "$destination" -ef "$build" ]] || ! verify_app "$destination"; then
            echo "Refusing to replace $destination" >&2
            exit 1
        fi
        installed=$(plutil -extract CFBundleVersion raw "$destination/Contents/Info.plist")
        if [[ ! "$installed" =~ ^[0-9]+$ ]] || (( 10#$installed > 10#$version )); then
            echo "Refusing to downgrade $destination" >&2
            exit 1
        fi
    fi

    # Stage on the destination volume so the final moves are local renames.
    stage=$(mktemp -d "$(dirname "$destination")/.inkrelay.XXXXXXXX")
    # shellcheck disable=SC2317,SC2329 # Invoked by the EXIT trap below.
    cleanup_install() {
        if [[ -d "$stage/previous" ]]; then
            if [[ -e "$destination" || -L "$destination" ]]; then
                echo "Previous app preserved in $stage/previous" >&2
                return
            fi
            mv "$stage/previous" "$destination" || return
            "$registrar" -f "$destination" >/dev/null 2>&1 || true
        fi
        rm -rf -- "$stage"
    }
    trap cleanup_install EXIT
    unregister_app "$build"
    mv "$build" "$stage/InkRelay.app"
    # The builder already verified the signature in strict mode. Finder may
    # attach metadata during an iCloud move. Check the signed content again.
    verify_app "$stage/InkRelay.app"
    if [[ -d "$destination" ]]; then
        unregister_app "$destination"
        mv "$destination" "$stage/previous"
    fi
    mv "$stage/InkRelay.app" "$destination"
    if ! verify_app "$destination"; then
        mv "$destination" "$stage/failed"
        exit 1
    fi
    rm -rf -- "$stage/previous"
    echo "Installed $destination (build $version)"
)

deploy() {
    local directory app
    directory=$(git config --local --get inkrelay.installDirectory || echo "$HOME/Applications")
    [[ -n "$directory" ]] || return 1
    if [[ ${1:-} != --refresh-only ]]; then mkdir -p -- "$directory"; fi
    directory=$(cd "$directory" && pwd -P)
    app="$directory/InkRelay.app"
    if [[ ${1:-} == --refresh-only ]]; then
        verify_app "$app" || { echo "Cannot verify $app" >&2; return 1; }
        unregister_app "$app"
        refresh_registration "$app"
        return
    fi
    if [[ "$directory" == "$PWD/.build" || "$directory" == "$PWD/.build/"* ]]; then
        echo "Choose an install directory outside .build." >&2
        return 1
    fi
    if [[ -e "$app" || -L "$app" ]]; then
        verify_app "$app" || { echo "Refusing to replace $app" >&2; return 1; }
    fi
    if [[ -L .build || -L .build/InkRelay.app ]] ||
        { [[ -e .build/InkRelay.app ]] && ! verify_app "$PWD/.build/InkRelay.app"; }; then
        echo "Unexpected build path. Check .build/InkRelay.app." >&2
        return 1
    fi
    ./scripts/build-app.sh "$@"
    install_app "$PWD/.build/InkRelay.app" "$app"
    refresh_registration "$app" || echo "Installed successfully. Menu refresh is pending." >&2
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    cd "$(dirname "$0")/.."
    deploy "$@"
fi

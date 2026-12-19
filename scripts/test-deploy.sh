#!/bin/bash
# Exercise real signed bundles in a disposable directory without touching the
# login session, Spotlight index or the user's Applications folder.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/deploy.sh
script="$PWD/scripts/deploy.sh"
fixture="${1:-$PWD/.build/InkRelay.app}"
verify_app "$fixture"
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
git init -q
mkdir -p "Test Apps" .build retired unrelated
build="$PWD/.build/InkRelay.app"
target="$PWD/Test Apps/InkRelay.app"
registrar="$PWD/registrar"
cat > "$registrar" <<'MOCK'
#!/bin/bash
printf '%s %s\n' "$1" "$2" >> registrations
MOCK
chmod +x "$registrar"
mdimport() { echo "index $1" >> registrations; }
git config --local --add inkrelay.previousDirectory retired
git config --local --add inkrelay.previousDirectory unrelated
ditto --norsrc --noextattr "$fixture" unrelated/InkRelay.app
for _ in 1 2; do
    ditto --norsrc --noextattr "$fixture" "$build"
    install_app "$build" "$target"
    refresh_registration "$target"
    verify_app "$target"
    [[ ! -e "$build" && -z $(find "Test Apps" -name '.inkrelay.*' -print -quit) ]]
done
[[ $(grep -Fxc -- "-f $target" registrations) == 2 ]]
[[ $(grep -Fxc -- "-u $target" registrations) == 1 ]]
[[ $(grep -Fxc -- "-u $build" registrations) == 2 ]]
[[ $(grep -Fxc -- "-u $PWD/retired/InkRelay.app" registrations) == 2 ]]
! grep -Fq 'unrelated' registrations || exit 1
verify_app unrelated/InkRelay.app

# Still request a Spotlight import if the login session is unavailable.
if registrar=/usr/bin/false refresh_registration "$target"; then
    echo "Unexpected registration success" >&2
    exit 1
fi
[[ $(grep -Fxc -- "index $target" registrations) == 3 ]]
verify_app "$target"

# Simulate a failed final rename and verify that the old app is restored.
ditto --norsrc --noextattr "$fixture" "$build"
if bash -e -c '
    source "$1"
    registrar="$2"
    mv() {
        if [[ $1 == */.inkrelay.*/InkRelay.app ]]; then return 1; fi
        command mv "$@"
    }
    install_app "$3" "$4"
' bash "$script" "$registrar" "$build" "$target"; then
    echo "Unexpectedly accepted a failed install" >&2
    exit 1
fi
verify_app "$target"
[[ ! -e "$build" && -z $(find "Test Apps" -name '.inkrelay.*' -print -quit) ]]

# Leave unrelated, linked and newer destinations intact.
reject_install() {
    if bash -e -c 'source "$1"; registrar="$2"; install_app "$3" "$4"' \
        bash "$script" "$registrar" "$build" "$target"; then
        echo "Unsafe install accepted" >&2
        exit 1
    fi
    verify_app "$build"
}
ditto --norsrc --noextattr "$fixture" "$build"
mv "$target" original
ln -s "$PWD/original" "$target"
reject_install
[[ -L "$target" ]]
unlink "$target"
mkdir "$target"
echo keep > "$target/keep"
reject_install
[[ -f "$target/keep" ]]
mv "$target" other
mv original "$target"
plutil -replace CFBundleVersion -string 99999999 "$target/Contents/Info.plist"
codesign --force --sign - "$target"
reject_install
[[ $(plutil -extract CFBundleVersion raw "$target/Contents/Info.plist") == 99999999 ]]
echo "Deployment checks passed."

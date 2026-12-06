#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
project_root=$(CDPATH= cd -- "$script_dir/.." && pwd)
app_install_dir=${CLIPBOX_APP_INSTALL_DIR:-"$HOME/Applications"}
app_destination="$app_install_dir/ClipBox.app"
runtime_bin_dir="$HOME/Library/Application Support/ClipBox/bin"
runtime_cli="$runtime_bin_dir/clipbox"
bundle_id=io.github.LJY0317.ClipBox

assert_replaceable_app() {
    app=$1
    if [ ! -e "$app" ]; then
        return
    fi
    plist="$app/Contents/Info.plist"
    existing_id=$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$plist" 2>/dev/null || true)
    if [ "$existing_id" != "$bundle_id" ]; then
        printf '%s\n' "Refusing to replace app with bundle id '$existing_id': $app" >&2
        exit 1
    fi
}

choose_cli_bin_dir() {
    if [ -n "${CLIPBOX_CLI_BIN_DIR:-}" ]; then
        printf '%s\n' "$CLIPBOX_CLI_BIN_DIR"
        return
    fi

    old_ifs=$IFS
    IFS=:
    for candidate in $PATH; do
        case "$candidate" in
            /opt/homebrew/bin|/usr/local/bin|"$HOME/.local/bin")
                if [ -d "$candidate" ] && [ -w "$candidate" ]; then
                    IFS=$old_ifs
                    printf '%s\n' "$candidate"
                    return
                fi
                ;;
        esac
    done
    IFS=$old_ifs

    mkdir -p "$HOME/.local/bin"
    printf '%s\n' "$HOME/.local/bin"
}

cli_bin_dir=$(choose_cli_bin_dir)
cli_link="$cli_bin_dir/clipbox"

cd "$project_root"

printf '%s\n' 'Building native ClipBox.app...'
packaged_app=$(/bin/sh "$project_root/tools/package-app.sh")

printf '%s\n' 'Building ClipBox CLI...'
swift build -c release --product clipbox
release_bin_dir=$(swift build -c release --show-bin-path)
source_cli="$release_bin_dir/clipbox"

old_requirement=''
if [ -d "$app_destination" ]; then
    old_requirement=$(/usr/bin/codesign -dr - "$app_destination" 2>&1 | tail -1 || true)
fi
new_requirement=$(/usr/bin/codesign -dr - "$packaged_app" 2>&1 | tail -1 || true)
if printf '%s' "$old_requirement" | /usr/bin/grep -q 'cdhash H' && \
   printf '%s' "$new_requirement" | /usr/bin/grep -q 'cdhash H' && \
   [ "$old_requirement" != "$new_requirement" ]; then
    printf '%s\n' 'Note: this development build uses a new ad-hoc code identity. macOS privacy grants tied to the previous ClipBox CDHash may not carry over.'
    printf '%s\n' 'Set CLIPBOX_CODESIGN_IDENTITY to a stable local code-signing identity when repeated TCC-protected browser access is required.'
elif printf '%s' "$old_requirement" | /usr/bin/grep -q 'cdhash H' && \
     ! printf '%s' "$new_requirement" | /usr/bin/grep -q 'cdhash H'; then
    printf '%s\n' 'ClipBox is moving from ad-hoc signing to a stable certificate-based identity.'
    printf '%s\n' 'A one-time macOS privacy re-approval may be required for this newly identified app.'
elif [ -n "$old_requirement" ] && [ "$old_requirement" != "$new_requirement" ] && \
     ! printf '%s' "$old_requirement" | /usr/bin/grep -q 'cdhash H' && \
     ! printf '%s' "$new_requirement" | /usr/bin/grep -q 'cdhash H'; then
    printf '%s\n' 'Warning: the certificate-based designated requirement changed between installed and new ClipBox builds.' >&2
    printf '%s\n' 'Review the signing identity before relying on existing macOS privacy grants.' >&2
fi

mkdir -p "$app_install_dir" "$runtime_bin_dir" "$cli_bin_dir"
assert_replaceable_app "$app_destination"
if [ -e "$cli_link" ] || [ -L "$cli_link" ]; then
    if [ ! -L "$cli_link" ] || [ "$(readlink "$cli_link")" != "$runtime_cli" ]; then
        printf '%s\n' "Refusing to replace existing command at $cli_link" >&2
        exit 1
    fi
fi

# Prepare both artifacts and keep rollback copies on the same filesystems.
staged_app=''
staged_cli=''
committed=0
replacing=0
new_link=0

finish_install() {
    status=$?
    trap - EXIT HUP INT TERM
    if [ "$committed" -ne 1 ] && [ "$replacing" -eq 1 ]; then
        # The staged artifact disappearing means its rename completed.
        # Never treat an empty mktemp placeholder as a previous installation.
        if [ ! -e "$staged_app/ClipBox.app" ]; then
            rm -rf "$app_destination" || status=1
        fi
        if [ ! -e "$staged_cli/clipbox" ]; then
            rm -f "$runtime_cli" || status=1
        fi
        if [ "$new_link" -eq 1 ] && [ -L "$cli_link" ] && [ "$(readlink "$cli_link")" = "$runtime_cli" ]; then
            rm -f "$cli_link" || status=1
        fi
        if [ -e "$staged_app/previous.app" ]; then
            if [ -e "$app_destination" ] || [ -L "$app_destination" ] || ! mv "$staged_app/previous.app" "$app_destination"; then
                printf 'Restore manually from: %s\n' "$staged_app/previous.app" >&2
                staged_app=''
                status=1
            fi
        fi
        if [ -e "$staged_cli/previous" ]; then
            if [ -e "$runtime_cli" ] || [ -L "$runtime_cli" ] || ! mv "$staged_cli/previous" "$runtime_cli"; then
                printf 'Restore manually from: %s\n' "$staged_cli/previous" >&2
                staged_cli=''
                status=1
            fi
        fi
    fi
    if [ -n "$staged_app" ]; then rm -rf "$staged_app"; fi
    if [ -n "$staged_cli" ]; then rm -rf "$staged_cli"; fi
    exit "$status"
}
trap finish_install EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

staged_app=$(mktemp -d "$app_install_dir/.clipbox-app.XXXXXXXX")
staged_cli=$(mktemp -d "$runtime_bin_dir/.clipbox-cli.XXXXXXXX")
/usr/bin/ditto "$packaged_app" "$staged_app/ClipBox.app"
cp "$source_cli" "$staged_cli/clipbox"
chmod 755 "$staged_cli/clipbox"
/usr/bin/codesign --verify --strict "$staged_app/ClipBox.app"

replacing=1
if [ -d "$app_destination" ]; then
    mv "$app_destination" "$staged_app/previous.app"
fi
mv "$staged_app/ClipBox.app" "$app_destination"
if [ -e "$runtime_cli" ]; then
    mv "$runtime_cli" "$staged_cli/previous"
fi
mv "$staged_cli/clipbox" "$runtime_cli"
if [ ! -L "$cli_link" ]; then
    new_link=1
    ln -s "$runtime_cli" "$cli_link"
fi
committed=1

printf '%s\n' ''
printf '%s\n' 'ClipBox development install complete.'
printf '  App: %s\n' "$app_destination"
printf '  CLI: %s -> %s\n' "$cli_link" "$runtime_cli"

case ":$PATH:" in
    *":$cli_bin_dir:"*) ;;
    *)
        printf '%s\n' "  Note: $cli_bin_dir is not currently in PATH. Add it to your shell PATH to run 'clipbox' by name."
        ;;
esac

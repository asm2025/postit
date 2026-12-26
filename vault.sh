#!/usr/bin/env bash
# The vault: !ref/vault/ and its encrypted archive, !ref/vault.7z. Twin: vault.ps1.
set -euo pipefail
POSTIT_SCRIPT_NAME=vault
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/scripts/lib/common.sh"

usage() {
    cat <<'EOF'
vault - create, pack, unpack, and check the secrets in !ref/vault/ and !ref/vault.7z.

USAGE
  ./vault.sh init [environment] [--force]
  ./vault.sh <command> [--force] [--new-password]

COMMANDS
  init      Write every missing vault file and key of one environment (default:
            development) with new random values. Never changes a value that is
            already there. Needs no password and no 7-Zip. Refuses when the archive
            exists but the environment is not unpacked, unless --force
  unpack    Extract !ref/vault.7z into !ref/vault/. Refuses when !ref/vault/
            already holds files, unless --force
  pack      Re-pack !ref/vault/ into !ref/vault.7z (AES-256, file names encrypted
            too), every environment included, .gitkeep left out. The old archive
            is replaced only when 7-Zip succeeds. Refuses to drop a file that only
            the archive holds, unless --force
  check     Compare the archive with !ref/vault/ file by file (SHA-256) and list
            the files that differ, by name only
  help      Show this help (also -h, --help, or no command)

  The password is read once, not echoed, and handed to 7-Zip on its input; it never
  becomes an argument. pack checks it opens the current archive first, so a typo
  cannot re-key the vault.

OPTIONS
  --force          init: create new secrets although the archive may hold shared ones
                   unpack: overwrite the files already in !ref/vault/
                   pack: drop the files that only the archive holds
  --new-password   pack: change the archive's password (asked twice); also how the
                   first archive is made

EXAMPLES
  ./vault.sh unpack                     First run on a new machine
  ./vault.sh init development --force   First run without the archive password
  ./vault.sh check                      Did anything change since the last pack?
  ./vault.sh pack                       After editing a vault file; then commit
                                        !ref/vault.7z

EXIT CODES
  0  success; check: the archive matches !ref/vault/
  1  usage error, a refused guard, or a failure (a wrong password included)
  2  check: the archive and !ref/vault/ differ

MORE
  docs/scripts.md                       every operator script and the recipes
  README.md, "Environment files and secrets"
  Every committed archive stays readable with the password it was made with, so
  rotating a leaked secret means rotating the secret itself. pack keeps
  production/ until plan 03 G1 picks a secret store.
EOF
}

command="${1:-help}"
[ $# -gt 0 ] && shift

case "$command" in
    help | -h | --help)
        usage
        exit 0
        ;;
    init | unpack | pack | check) ;;
    *)
        usage >&2
        die "unknown command: $command"
        ;;
esac

force=0
new_password=0
environment=""
for arg in "$@"; do
    case "$arg" in
        --force) force=1 ;;
        --new-password)
            [ "$command" != init ] || die "init takes no --new-password"
            new_password=1
            ;;
        *)
            if [ "$command" = init ] && [ -z "$environment" ] && [ -n "$(parse_environment "$arg")" ]; then
                environment="$arg"
            else
                die "unknown argument: $arg"
            fi
            ;;
    esac
done

vault="$(vault_dir)"
parent="$(dirname "$vault")"
name="$(basename "$vault")"
archive="${POSTIT_VAULT_ARCHIVE:-$POSTIT_ROOT/!ref/vault.7z}"

# --- init: runs before 7-Zip is looked for, because it does not need it ---

# random_base62 <length>: one character at a time, rejecting bytes that would bias it.
random_base62() {
    local alphabet=0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz value="" byte
    while [ ${#value} -lt "$1" ]; do
        for byte in $(od -An -v -N64 -tu1 /dev/urandom); do
            [ "$byte" -lt 248 ] && [ ${#value} -lt "$1" ] && value+="${alphabet:byte % 62:1}"
        done
    done
    printf '%s' "$value"
}

# A P-256 private key as `cargo xtask vapid-keygen` prints it: 32 bytes in base64url. Any 32
# bytes below the curve order are one; a leading "_" (first byte 0xfc or more) is drawn again.
random_vapid_key() {
    local value=_
    while [ "${value:0:1}" = _ ]; do
        value="$(head -c 32 /dev/urandom | base64 | tr '+/' '-_' | tr -d '=\r\n')"
    done
    printf '%s' "$value"
}

# Percent-encodes everything but the unreserved URL characters, byte by byte.
url_encode() {
    local LC_ALL=C text="$1" i char
    for ((i = 0; i < ${#text}; i++)); do
        char="${text:i:1}"
        case "$char" in
            [A-Za-z0-9._~-]) printf '%s' "$char" ;;
            *) printf '%%%02X' "$(($(printf '%d' "'$char") & 255))" ;;
        esac
    done
}

# fill_file <file> <KEY value>...: gives every key that is missing or empty its value and
# leaves the rest alone. A file that needs nothing is not rewritten; one that does is
# written beside it and moved over it, with LF endings and no BOM.
fill_file() {
    local file="$1" existed=0 line key value current index i
    local -a lines=() added=()
    shift
    if [ -f "$file" ]; then
        existed=1
        while IFS= read -r line || [ -n "$line" ]; do
            [ ${#lines[@]} -gt 0 ] || line="${line#$'\xef\xbb\xbf'}"
            # Not inside lines+=(...): Bash keeps the CR there.
            line="${line%$'\r'}"
            lines+=("$line")
        done <"$file"
    fi
    while [ $# -gt 0 ]; do
        key="$1" value="$2" index=-1 current=""
        shift 2
        # The last line wins, as in env_value.
        for ((i = 0; i < ${#lines[@]}; i++)); do
            if [[ "${lines[i]}" =~ ^[[:space:]]*"$key"=(.*)$ ]]; then
                index=$i
                current="${BASH_REMATCH[1]}"
            fi
        done
        case "$current" in '' | "''" | '""') ;; *) continue ;; esac
        # Compose expands $ in an unquoted value (README: "Environment files and secrets").
        [[ "$value" =~ ^[A-Za-z0-9._~-]*$ || "$value" == *"'"* ]] || value="'$value'"
        if [ "$index" -ge 0 ]; then lines[index]="$key=$value"; else lines+=("$key=$value"); fi
        added+=("$key")
    done
    [ ${#added[@]} -gt 0 ] || return 0
    init_changed=1
    # A global, so the EXIT trap still sees it.
    init_tmp="$file.tmp.$$"
    printf '%s\n' "${lines[@]}" >"$init_tmp"
    mv -f "$init_tmp" "$file"
    if [ "$existed" = 1 ]; then
        say "updated $environment/$(basename "$file"): ${added[*]}"
    else
        say "created $environment/$(basename "$file")"
    fi
}

do_init() {
    environment="${environment:-development}"
    local dir="$vault/$environment" user pass host=localhost
    if [ "$force" = 0 ] && [ -f "$archive" ] && { [ ! -d "$dir" ] || [ -z "$(list_files "$dir")" ]; }; then
        die "$archive exists but $environment is not unpacked: run ./vault.sh unpack, or init $environment --force to create new secrets of your own"
    fi
    umask 077
    mkdir -p "$dir"
    init_changed=0
    init_tmp="$dir/.init.tmp.$$"
    trap 'rm -f "$init_tmp"' EXIT

    [ "$environment" = development ] || host="<${environment^^}_DB_HOST>"
    fill_file "$dir/postgres.env" POSTGRES_USER postgres POSTGRES_PASSWORD "$(random_base62 43)"
    # Every other file repeats this one login.
    user="$(env_value "$dir/postgres.env" POSTGRES_USER)"
    pass="$(env_value "$dir/postgres.env" POSTGRES_PASSWORD)"
    fill_file "$dir/postgres.env" DATABASE_URL "postgres://$(url_encode "$user"):$(url_encode "$pass")@$host:5432/postit"

    local -a keys=(
        POSTIT__DATABASE__USERNAME "$user"
        POSTIT__DATABASE__PASSWORD "$pass"
        POSTIT__AUDIT__PSEUDONYM_KEY "$(random_base62 43)"
    )
    if [ "$environment" = development ]; then
        keys+=(POSTIT__PLATFORMS__MOCK_OAUTH__CLIENT_SECRET "$(random_base62 43)")
    else
        # A rotated vault may hold only a later key version; do not bring version 1 back.
        grep -qE '^[[:space:]]*POSTIT__VAULT__KEYS__[1-9][0-9]*=.' "$dir/postit.env" 2>/dev/null ||
            keys+=(POSTIT__VAULT__KEYS__1 "$(random_base62 43)")
        keys+=(POSTIT__MEDIA__SIGNING_KEY "$(random_base62 43)" POSTIT__EMAIL__SIGNING_KEY "$(random_base62 43)" POSTIT__EMAIL__HASH_KEY "$(random_base62 43)")
    fi
    keys+=(POSTIT__PUSH__VAPID_PRIVATE_KEY "$(random_vapid_key)")
    fill_file "$dir/postit.env" "${keys[@]}"

    if [ "$environment" = development ]; then
        # Zitadel requires a master key of exactly 32 characters.
        fill_file "$dir/zitadel.env" ZITADEL_MASTERKEY "$(random_base62 32)" \
            ZITADEL_DATABASE_POSTGRES_ADMIN_USERNAME "$user" ZITADEL_DATABASE_POSTGRES_ADMIN_PASSWORD "$pass" \
            ZITADEL_DATABASE_POSTGRES_USER_USERNAME "$user" ZITADEL_DATABASE_POSTGRES_USER_PASSWORD "$pass"
        fill_file "$dir/zitadel-login.env" ZITADEL_SESSION_COOKIE_SECRET "$(random_base62 43)"
    fi
    [ "$init_changed" = 1 ] || say "$environment is complete; nothing changed"
    if [ "$environment" = development ] && [ -z "$(env_value "$dir/postit.env" POSTIT__IDENTITY_MAIL__SIGNING_KEY)" ]; then
        say "cargo xtask zitadel-bootstrap adds POSTIT__IDENTITY_MAIL__SIGNING_KEY once the stack is up"
    fi
}

# Relative paths of the files under a directory, .gitkeep left out, sorted.
list_files() { (cd "$1" && find . -type f ! -name .gitkeep | sed 's#^\./##' | LC_ALL=C sort); }

if [ "$command" = init ]; then
    do_init
    exit 0
fi

# --- the archive ---

# POSTIT_7Z, else 7z or 7za on PATH, else the Windows installer's default location.
seven_zip() {
    if [ -n "${POSTIT_7Z:-}" ]; then
        command -v "$POSTIT_7Z" >/dev/null 2>&1 && printf '%s' "$POSTIT_7Z"
        return 0
    fi
    command -v 7z 2>/dev/null || command -v 7za 2>/dev/null ||
        { [ -f "C:/Program Files/7-Zip/7z.exe" ] && printf '%s' "C:/Program Files/7-Zip/7z.exe"; } || true
}

sz="$(seven_zip)"
[ -n "$sz" ] ||
    die "7-Zip is not installed: get it from https://www.7-zip.org/ (Linux: p7zip-full), or open !ref/vault.7z in the 7-Zip GUI as README.md describes"

# ask_password <variable> <prompt>: one line from standard input, not echoed on a terminal.
# The password then reaches 7-Zip on its standard input, never as an argument.
ask_password() {
    local value=""
    printf '%s' "$2" >&2
    if [ -t 0 ]; then
        IFS= read -rs value || true
    else
        IFS= read -r value || true
    fi
    echo >&2
    printf -v "$1" '%s' "${value%$'\r'}"
}

# with_password <password> <7z arguments...>: runs 7-Zip with the password on its input.
with_password() {
    local pw="$1"
    shift
    printf '%s\n' "$pw" | "$sz" "$@" >/dev/null
}

# The extracted tree: the archive's own vault/ folder, or its top when it has none.
tree_root() {
    if [ -d "$1/$name" ]; then printf '%s' "$1/$name"; else printf '%s' "$1"; fi
}

do_unpack() {
    [ -f "$archive" ] || die "no archive at $archive"
    mkdir -p "$vault"
    if [ "$force" = 0 ] && [ -n "$(list_files "$vault")" ]; then
        die "$vault already holds files; run ./vault.sh check to compare, or unpack --force to overwrite them"
    fi
    # Extracted next to the files (inside the git-ignored vault folder), then moved in.
    # A global, so the EXIT trap still sees it.
    staging="$vault/.unpack.$$"
    trap 'rm -rf "$staging"' EXIT
    local password
    ask_password password "Vault password: "
    with_password "$password" x -o"$staging" "$archive" ||
        die "7-Zip could not extract $archive (a wrong password?); $vault is unchanged"
    cp -R "$(tree_root "$staging")"/. "$vault"/
    say "unpacked into $vault"
}

# archive_files <password>: the files the current archive holds, relative to vault/, with
# forward slashes, .gitkeep left out. Its technical listing names each entry's path, then its
# attributes (D for a folder). Fails when 7-Zip does.
archive_files() {
    printf '%s\n' "$1" | "$sz" l -slt -ba "$archive" 2>/dev/null | tr -d '\r' | tr '\\' / |
        awk -v top="$name/" '
            /^Path = / { path = substr($0, 8) }
            /^Attributes = / && !/^Attributes = D/ {
                if (index(path, top) == 1) path = substr(path, length(top) + 1)
                if (path !~ /(^|\/)\.gitkeep$/) print path
            }'
}

do_pack() {
    [ -d "$vault" ] && [ -n "$(list_files "$vault")" ] || die "nothing to pack: $vault holds no files"
    local password again held file
    local -a dropped=()
    if [ -f "$archive" ] && [ "$new_password" = 0 ]; then
        # 7-Zip takes any password for a new archive, so a typo would re-key the vault:
        # the password must open the current archive first.
        ask_password password "Vault password: "
        [ -n "$password" ] || die "no password given; nothing was packed"
        with_password "$password" t "$archive" 2>/dev/null ||
            die "that password does not open $archive; nothing was packed (pack --new-password changes it on purpose)"
        if [ "$force" = 0 ]; then
            held="$(archive_files "$password")" || die "7-Zip could not list $archive; nothing was packed"
            while IFS= read -r file; do
                [ -z "$file" ] || [ -f "$vault/$file" ] || dropped+=("$file")
            done <<<"$held"
            if [ ${#dropped[@]} -gt 0 ]; then
                echo "vault: only the archive holds these files, and packing would drop them:" >&2
                printf '  %s\n' "${dropped[@]}" >&2
                die "nothing was packed; run ./vault.sh unpack --force to get them back (it overwrites the files in $vault with the archive's), or pack --force to drop them"
            fi
        fi
    else
        ask_password password "New vault password: "
        [ -n "$password" ] || die "no password given; nothing was packed"
        ask_password again "Repeat the new password: "
        [ "$password" = "$again" ] || die "the two passwords did not match; nothing was packed"
    fi
    # A global, so the EXIT trap still sees it.
    pack_tmp="$archive.tmp.$$.7z"
    rm -f "$pack_tmp"
    trap 'rm -f "$pack_tmp"' EXIT
    # From the vault's parent, so every entry sits under vault/ in the archive.
    (cd "$parent" && with_password "$password" a -p -mhe=on '-xr!.gitkeep' "$pack_tmp" "$name") ||
        die "7-Zip failed; $archive is unchanged"
    mv -f "$pack_tmp" "$archive"
    say "packed $vault into $archive; commit it"
}

do_check() {
    [ -f "$archive" ] || die "no archive at $archive"
    local a b differ=0 file
    # Outside the repository and owner-only (mktemp -d); a global, so the EXIT trap still
    # sees it, and in native form, so 7z.exe extracts where this script looks.
    check_tmp="$(native_path "$(mktemp -d -t postit-vault-check.XXXXXXXXXX)")"
    trap 'rm -rf "$check_tmp"' EXIT
    chmod 700 "$check_tmp" 2>/dev/null || true
    local password
    ask_password password "Vault password: "
    with_password "$password" x -o"$check_tmp" "$archive" ||
        die "7-Zip could not extract $archive (a wrong password?)"
    a="$(tree_root "$check_tmp")"
    b="$vault"
    while IFS= read -r file; do
        [ -n "$file" ] || continue
        if [ ! -f "$a/$file" ]; then
            echo "only in $vault: $file"
            differ=1
        elif [ ! -f "$b/$file" ]; then
            echo "only in the archive: $file"
            differ=1
        elif [ "$(sha256sum <"$a/$file" | cut -d' ' -f1)" != "$(sha256sum <"$b/$file" | cut -d' ' -f1)" ]; then
            echo "changed: $file"
            differ=1
        fi
    done < <({ list_files "$a"; list_files "$b"; } | LC_ALL=C sort -u)
    if [ "$differ" = 1 ]; then
        say "the archive and $vault differ; ./vault.sh pack to update the archive"
        exit 2
    fi
    say "the archive matches $vault"
}

case "$command" in
    unpack) do_unpack ;;
    pack) do_pack ;;
    check) do_check ;;
esac

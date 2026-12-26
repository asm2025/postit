#!/usr/bin/env bash
# Tests `vault init` in vault.sh and vault.ps1 against throwaway vault folders. init needs
# no 7-Zip, so unlike tests/scripts/vault.sh this file never skips: POSTIT_7Z names a file
# that does not exist. Run: bash tests/scripts/vault_init.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
export POSTIT_7Z="/no/such/7z"

vault_at() {
    vault="$work/ref/vault"
    export POSTIT_VAULT_DIR="$vault" POSTIT_VAULT_ARCHIVE="$work/ref/vault.7z"
    mkdir -p "$work/ref"
}

# value <environment/file> <KEY>: the raw text after KEY=, of its only line.
value() { sed -n "s/^$2=//p" "$vault/$1"; }
keys() { sed 's/=.*//' "$vault/$1" | tr '\n' ' '; }

# Each twin starts from an empty vault, and `inspect` checks what each one wrote.
fresh_each() {
    twin_setup() { rm -rf "${vault:?}"; }
    twin_after() { inspect "$1"; }
}

random='^[0-9A-Za-z]{43}$'

test_init_development_writes_every_file() {
    vault_at
    fresh_each
    inspect() {
        local pass text="$out$err" f
        [ "$1" = sh ] || text="$(cat "$work/.ps.out" "$work/.ps.err")"
        pass="$(value development/postgres.env POSTGRES_PASSWORD)"
        check "$1: postgres user" is "$(value development/postgres.env POSTGRES_USER)" postgres
        check "$1: random password" matches "$pass" "$random"
        check "$1: DATABASE_URL" is "$(value development/postgres.env DATABASE_URL)" "'postgres://postgres:$pass@localhost:5432/postit'"
        check "$1: postit.env keys ($(keys development/postit.env))" is "$(keys development/postit.env)" \
            "POSTIT__DATABASE__USERNAME POSTIT__DATABASE__PASSWORD POSTIT__AUDIT__PSEUDONYM_KEY POSTIT__PLATFORMS__MOCK_OAUTH__CLIENT_SECRET POSTIT__PUSH__VAPID_PRIVATE_KEY "
        check "$1: same login in postit.env" is "$(value development/postit.env POSTIT__DATABASE__PASSWORD)" "$pass"
        check "$1: audit key" matches "$(value development/postit.env POSTIT__AUDIT__PSEUDONYM_KEY)" "$random"
        check "$1: VAPID key" matches "$(value development/postit.env POSTIT__PUSH__VAPID_PRIVATE_KEY)" '^[0-9A-Za-z-][0-9A-Za-z_-]{42}$'
        check "$1: master key" matches "$(value development/zitadel.env ZITADEL_MASTERKEY)" '^[0-9A-Za-z]{32}$'
        check "$1: Zitadel admin login" is "$(value development/zitadel.env ZITADEL_DATABASE_POSTGRES_ADMIN_PASSWORD)" "$pass"
        check "$1: Zitadel user login" is "$(value development/zitadel.env ZITADEL_DATABASE_POSTGRES_USER_PASSWORD)" "$pass"
        check "$1: login cookie secret" matches "$(value development/zitadel-login.env ZITADEL_SESSION_COOKIE_SECRET)" "$random"
        check "$1: no other environment, nothing left behind" is "$(cd "$vault" && find . -type f | LC_ALL=C sort | tr '\n' ' ')" \
            "./development/postgres.env ./development/postit.env ./development/zitadel-login.env ./development/zitadel.env "
        check "$1: LF only" lacks "$(cat "$vault"/development/*.env)" $'\r'
        for f in "$vault"/development/*.env; do
            check "$1: no BOM in $f" matches "$(head -c 1 "$f")" '^[PZ]$'
        done
        check "$1: no value is printed" lacks "$text" "$pass"
        case "$(uname -s)" in
            MINGW* | MSYS* | CYGWIN*) ;;
            Linux) check "$1: owner-only" is "$(stat -c %a "$vault/development" "$vault"/development/*.env | tr '\n' ' ')" "700 600 600 600 600 " ;;
        esac
    }
    twin vault init
    check "exit 0 ($err $ps_err)" is "$code" 0
    out_has "created development/postit.env"
    out_has "zitadel-bootstrap"
}

test_init_qa_and_production_keys() {
    vault_at
    fresh_each
    local env
    for env in qa production; do
        inspect() {
            local vault_key media email hash
            vault_key="$(value "$env/postit.env" POSTIT__VAULT__KEYS__1)"
            media="$(value "$env/postit.env" POSTIT__MEDIA__SIGNING_KEY)"
            email="$(value "$env/postit.env" POSTIT__EMAIL__SIGNING_KEY)"
            hash="$(value "$env/postit.env" POSTIT__EMAIL__HASH_KEY)"
            check "$1 $env: vault key" matches "$vault_key" "$random"
            check "$1 $env: media key" matches "$media" "$random"
            check "$1 $env: email key" matches "$email" "$random"
            check "$1 $env: hash key" matches "$hash" "$random"
            check "$1 $env: distinct signing keys" lacks "$media" "$email"
            check "$1 $env: distinct hash key" lacks "$media$email" "$hash"
            check "$1 $env: host placeholder" has "$(value "$env/postgres.env" DATABASE_URL)" "@<${env^^}_DB_HOST>:5432/postit'"
            check "$1 $env: no Zitadel, no mock" lacks "$(ls "$vault/$env")$(keys "$env/postit.env")" "MOCK"
            check "$1 $env: no zitadel.env" test ! -e "$vault/$env/zitadel.env"
            check "$1 $env: no zitadel-login.env" test ! -e "$vault/$env/zitadel-login.env"
        }
        twin vault init "$env"
        check "$env: exit 0 ($err $ps_err)" is "$code" 0
        check "$env: no bootstrap hint" lacks "$out$ps_out" "zitadel-bootstrap"
        # doctor reads the vault init wrote.
        twin_setup() { :; }
        inspect() { :; }
        POSTIT_DOCTOR_ONLY=vault twin doctor check "$env"
        check "$env: doctor finds it complete ($out)" is "$code" 0
        fresh_each
    done
}

test_a_complete_vault_is_not_touched() {
    vault_at
    write_vault "$vault" qa
    printf "POSTIT__PUSH__VAPID_PRIVATE_KEY='kept'\r\n" >>"$vault/qa/postit.env"
    local before
    before="$(sha256sum "$vault"/qa/*)"
    twin vault init qa --force
    check "exit 0 ($err $ps_err)" is "$code" 0
    out_has "qa is complete"
    check "byte for byte unchanged" is "$(sha256sum "$vault"/qa/*)" "$before"
}

# A custom password with characters Compose and URLs treat specially, a BOM, CRLF endings,
# an empty key, and no final newline.
test_only_missing_and_empty_keys_are_filled() {
    vault_at
    twin_setup() {
        mkdir -p "$vault/development"
        printf '\xef\xbb\xbfPOSTGRES_USER=custom\r\nPOSTGRES_PASSWORD='"'"'p$s/w@rd'"'"'\r\n' >"$vault/development/postgres.env"
        printf "# mine\r\nPOSTIT__AUDIT__PSEUDONYM_KEY=\r\nPOSTIT__DATABASE__PASSWORD=other" >"$vault/development/postit.env"
    }
    twin_after() {
        check "$1: one user line, kept" is "$(value development/postgres.env POSTGRES_USER)" custom
        check "$1: password kept" is "$(value development/postgres.env POSTGRES_PASSWORD)" "'p\$s/w@rd'"
        check "$1: encoded URL" is "$(value development/postgres.env DATABASE_URL)" "'postgres://custom:p%24s%2Fw%40rd@localhost:5432/postit'"
        check "$1: existing value kept" is "$(value development/postit.env POSTIT__DATABASE__PASSWORD)" other
        check "$1: a rewritten file has no CR and no BOM" lacks "$(od -An -c "$vault"/development/*.env)" '\r'
        check "$1: BOM gone" is "$(head -c 1 "$vault/development/postgres.env")" P
        check "$1: comment kept first" is "$(head -n 1 "$vault/development/postit.env")" "# mine"
        check "$1: empty key filled in place" matches "$(sed -n 2p "$vault/development/postit.env")" '^POSTIT__AUDIT__PSEUDONYM_KEY=[0-9A-Za-z]{43}$'
        check "$1: missing key added" is "$(value development/postit.env POSTIT__DATABASE__USERNAME)" custom
        check "$1: a copied \$ is quoted" is "$(value development/zitadel.env ZITADEL_DATABASE_POSTGRES_ADMIN_PASSWORD)" "'p\$s/w@rd'"
        rm -rf "${vault:?}"
    }
    twin vault init development
    check "exit 0 ($err $ps_err)" is "$code" 0
    out_has "updated development/postit.env: POSTIT__DATABASE__USERNAME POSTIT__AUDIT__PSEUDONYM_KEY"
}

test_a_rotated_vault_key_is_left_alone() {
    vault_at
    VAULT_KEY=__missing__
    twin_setup() {
        write_vault "$vault" qa
        printf "POSTIT__VAULT__KEYS__2='rotated-key-0123456789abcdef01234567'\n" >>"$vault/qa/postit.env"
    }
    twin_after() { check "$1: no version 1" lacks "$(keys qa/postit.env)" "KEYS__1"; }
    twin vault init qa
    check "exit 0 ($err $ps_err)" is "$code" 0
}

# A second init on a vault that lacks only email.hash_key adds it and keeps every other line.
test_second_init_adds_only_the_hash_key() {
    vault_at
    twin_setup() {
        write_vault "$vault" qa
        printf "POSTIT__PUSH__VAPID_PRIVATE_KEY='vapid-key-secret-0123456789abcdefghijklmn'\n" >>"$vault/qa/postit.env"
        sed -i '/^POSTIT__EMAIL__HASH_KEY=/d' "$vault/qa/postit.env"
        cp "$vault/qa/postit.env" "$work/before.env"
    }
    twin_after() {
        check "$1: hash key added" matches "$(value qa/postit.env POSTIT__EMAIL__HASH_KEY)" "$random"
        check "$1: every other line unchanged" is \
            "$(grep -v '^POSTIT__EMAIL__HASH_KEY=' "$vault/qa/postit.env")" "$(cat "$work/before.env")"
    }
    twin vault init qa
    check "exit 0 ($err $ps_err)" is "$code" 0
    out_has "updated qa/postit.env: POSTIT__EMAIL__HASH_KEY"
}

# Without this, init and then pack would replace shared secrets on a fresh clone.
test_init_refuses_before_unpack_unless_forced() {
    vault_at
    : >"$work/ref/vault.7z"
    twin vault init development
    check "exit 1" is "$code" 1
    err_has "is not unpacked"
    check "nothing written" test ! -e "$vault"
    # A folder with only a .gitkeep is not unpacked either.
    mkdir -p "$vault/development"
    : >"$vault/development/.gitkeep"
    twin vault init development
    check ".gitkeep only: exit 1" is "$code" 1
    twin_setup() { rm -rf "${vault:?}"; }
    twin_after() { check "$1: written" test -f "$vault/development/postit.env"; }
    twin vault init development --force
    check "forced: exit 0 ($err $ps_err)" is "$code" 0
    check "the archive is untouched" test ! -s "$work/ref/vault.7z"
}

test_bad_arguments() {
    vault_at
    twin vault init staging
    check "unknown environment: exit 1" is "$code" 1
    err_has "unknown argument: staging"
    twin vault init qa production
    check "two environments: exit 1" is "$code" 1
    twin vault init --new-password
    check "--new-password: exit 1" is "$code" 1
    err_has "init takes no"
    twin vault unpack qa
    check "unpack takes no environment: exit 1" is "$code" 1
    check "nothing written" test ! -e "$vault"
}

run_tests

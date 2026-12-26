#!/usr/bin/env pwsh
# The vault: !ref/vault/ and its encrypted archive, !ref/vault.7z. Twin: vault.sh.

#Requires -Version 7

param(
    [switch]$Force,
    [switch]$NewPassword,
    # <command>
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Arguments = @()
)

$ErrorActionPreference = 'Stop'
$ScriptName = 'vault'
. (Join-Path $PSScriptRoot 'scripts/lib/common.ps1')

function Show-Usage {
    @'
vault - create, pack, unpack, and check the secrets in !ref/vault/ and !ref/vault.7z.

USAGE
  ./vault.ps1 init [environment] [-Force]
  ./vault.ps1 <command> [-Force] [-NewPassword]

COMMANDS
  init      Write every missing vault file and key of one environment (default:
            development) with new random values. Never changes a value that is
            already there. Needs no password and no 7-Zip. Refuses when the archive
            exists but the environment is not unpacked, unless -Force
  unpack    Extract !ref/vault.7z into !ref/vault/. Refuses when !ref/vault/
            already holds files, unless -Force
  pack      Re-pack !ref/vault/ into !ref/vault.7z (AES-256, file names encrypted
            too), every environment included, .gitkeep left out. The old archive
            is replaced only when 7-Zip succeeds. Refuses to drop a file that only
            the archive holds, unless -Force
  check     Compare the archive with !ref/vault/ file by file (SHA-256) and list
            the files that differ, by name only
  help      Show this help (also -h, --help, or no command)

  The password is read once, not echoed, and handed to 7-Zip on its input; it never
  becomes an argument. pack checks it opens the current archive first, so a typo
  cannot re-key the vault.

OPTIONS
  -Force           init: create new secrets although the archive may hold shared ones
                   unpack: overwrite the files already in !ref/vault/
                   pack: drop the files that only the archive holds
  -NewPassword     pack: change the archive's password (asked twice); also how the
                   first archive is made

EXAMPLES
  ./vault.ps1 unpack                    First run on a new machine
  ./vault.ps1 init development -Force   First run without the archive password
  ./vault.ps1 check                     Did anything change since the last pack?
  ./vault.ps1 pack                      After editing a vault file; then commit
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
'@
}

$command = if ($Arguments.Count -gt 0) { $Arguments[0] } else { 'help' }
if ($command -in @('help', '-h', '--help')) {
    Show-Usage
    exit 0
}
if ($command -cnotin @('init', 'unpack', 'pack', 'check')) {
    Show-Usage | ForEach-Object { [Console]::Error.WriteLine($_) }
    Stop-Script "unknown command: $command"
}
if ($command -ceq 'init' -and $NewPassword) { Stop-Script 'init takes no -NewPassword' }
$environment = ''
foreach ($arg in @($Arguments | Select-Object -Skip 1)) {
    if ($command -ceq 'init' -and -not $environment -and (Test-Environment $arg)) {
        $environment = $arg
    } else {
        Stop-Script "unknown argument: $arg"
    }
}

$vault = $VaultDir -replace '\\', '/'
$parent = Split-Path -Parent $vault
$name = Split-Path -Leaf $vault
$archive = if ($env:POSTIT_VAULT_ARCHIVE) { $env:POSTIT_VAULT_ARCHIVE } else { "$RepoRoot/!ref/vault.7z" }

# Relative paths of the files under a directory, .gitkeep left out, sorted.
function Get-Files([string]$Dir) {
    if (-not (Test-Path -LiteralPath $Dir -PathType Container)) { return @() }
    $full = (Resolve-Path -LiteralPath $Dir).ProviderPath
    return @(Get-ChildItem -LiteralPath $full -Recurse -File -Force |
            Where-Object { $_.Name -ne '.gitkeep' } |
            ForEach-Object { $_.FullName.Substring($full.Length).TrimStart('\', '/') -replace '\\', '/' } |
            Sort-Object -CaseSensitive)
}

# --- init: runs before 7-Zip is looked for, because it does not need it ---

function New-RandomBase62([int]$Length) {
    $alphabet = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz'
    return -join (1..$Length | ForEach-Object { $alphabet[[Security.Cryptography.RandomNumberGenerator]::GetInt32(62)] })
}

# A P-256 private key as `cargo xtask vapid-keygen` prints it: 32 bytes in base64url. Any 32
# bytes below the curve order are one; a leading "_" (first byte 0xfc or more) is drawn again.
function New-RandomVapidKey {
    do {
        $bytes = [Security.Cryptography.RandomNumberGenerator]::GetBytes(32)
        $value = [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
    } while ($value[0] -eq '_')
    return $value
}

# Owner-only on Linux and macOS, as umask 077 in the Bash half.
function Set-PrivateMode([string]$Path, [string]$Mode) {
    if (-not $IsWindows) { & chmod $Mode $Path }
}

$script:initChanged = $false

# Gives every key of $Values that is missing or empty its value and leaves the rest alone. A
# file that needs nothing is not rewritten; one that does is written beside it and moved over
# it, with LF endings and no BOM.
function Update-VaultFile([string]$File, [Collections.Specialized.OrderedDictionary]$Values) {
    $existed = Test-Path -LiteralPath $File -PathType Leaf
    $lines = [Collections.Generic.List[string]]::new()
    if ($existed) { $lines.AddRange([IO.File]::ReadAllLines($File)) }
    $added = @()
    foreach ($key in $Values.Keys) {
        $value = [string]$Values[$key]
        # The last line wins, as in Get-EnvValue.
        $index = -1
        $current = ''
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -cmatch "^\s*$([regex]::Escape($key))=(.*)$") {
                $index = $i
                $current = $Matches[1]
            }
        }
        if ($current -cnotin @('', "''", '""')) { continue }
        # Compose expands $ in an unquoted value (README: "Environment files and secrets").
        if ($value -cnotmatch '^[A-Za-z0-9._~-]*$' -and -not $value.Contains("'")) { $value = "'$value'" }
        if ($index -ge 0) { $lines[$index] = "$key=$value" } else { $lines.Add("$key=$value") }
        $added += $key
    }
    if ($added.Count -eq 0) { return }
    $script:initChanged = $true
    $tmp = "$File.tmp.$PID"
    try {
        [IO.File]::WriteAllText($tmp, '')
        Set-PrivateMode $tmp 600
        [IO.File]::WriteAllText($tmp, ($lines -join "`n") + "`n")
        Move-Item -LiteralPath $tmp -Destination $File -Force
    } finally {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
    $leaf = Split-Path -Leaf $File
    if ($existed) { Write-Say "updated $environment/${leaf}: $($added -join ' ')" } else { Write-Say "created $environment/$leaf" }
}

function Invoke-Init {
    if (-not $environment) { $script:environment = 'development' }
    $dir = "$vault/$environment"
    if (-not $Force -and (Test-Path -LiteralPath $archive -PathType Leaf) -and (Get-Files $dir).Count -eq 0) {
        Stop-Script "$archive exists but $environment is not unpacked: run ./vault.ps1 unpack, or init $environment -Force to create new secrets of your own"
    }
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
        New-Item -ItemType Directory -Force $dir | Out-Null
        Set-PrivateMode $dir 700
    }
    # .NET resolves a relative path against the process folder, not PowerShell's location.
    $dir = (Resolve-Path -LiteralPath $dir).ProviderPath -replace '\\', '/'

    $dbHost = if ($environment -ceq 'development') { 'localhost' } else { "<$($environment.ToUpperInvariant())_DB_HOST>" }
    Update-VaultFile "$dir/postgres.env" ([ordered]@{ POSTGRES_USER = 'postgres'; POSTGRES_PASSWORD = New-RandomBase62 43 })
    # Every other file repeats this one login.
    $user = Get-EnvValue "$dir/postgres.env" 'POSTGRES_USER'
    $pass = Get-EnvValue "$dir/postgres.env" 'POSTGRES_PASSWORD'
    Update-VaultFile "$dir/postgres.env" ([ordered]@{
            DATABASE_URL = "postgres://$([uri]::EscapeDataString($user)):$([uri]::EscapeDataString($pass))@${dbHost}:5432/postit"
        })

    $app = "$dir/postit.env"
    $values = [ordered]@{
        POSTIT__DATABASE__USERNAME   = $user
        POSTIT__DATABASE__PASSWORD   = $pass
        POSTIT__AUDIT__PSEUDONYM_KEY = New-RandomBase62 43
    }
    if ($environment -ceq 'development') {
        $values['POSTIT__PLATFORMS__MOCK_OAUTH__CLIENT_SECRET'] = New-RandomBase62 43
    } else {
        # A rotated vault may hold only a later key version; do not bring version 1 back.
        $hasKey = (Test-Path -LiteralPath $app -PathType Leaf) -and
            @([IO.File]::ReadAllLines($app) -cmatch '^\s*POSTIT__VAULT__KEYS__[1-9][0-9]*=.').Count -gt 0
        if (-not $hasKey) { $values['POSTIT__VAULT__KEYS__1'] = New-RandomBase62 43 }
        $values['POSTIT__MEDIA__SIGNING_KEY'] = New-RandomBase62 43
        $values['POSTIT__EMAIL__SIGNING_KEY'] = New-RandomBase62 43
        $values['POSTIT__EMAIL__HASH_KEY'] = New-RandomBase62 43
    }
    $values['POSTIT__PUSH__VAPID_PRIVATE_KEY'] = New-RandomVapidKey
    Update-VaultFile $app $values

    if ($environment -ceq 'development') {
        # Zitadel requires a master key of exactly 32 characters.
        Update-VaultFile "$dir/zitadel.env" ([ordered]@{
                ZITADEL_MASTERKEY                        = New-RandomBase62 32
                ZITADEL_DATABASE_POSTGRES_ADMIN_USERNAME = $user
                ZITADEL_DATABASE_POSTGRES_ADMIN_PASSWORD = $pass
                ZITADEL_DATABASE_POSTGRES_USER_USERNAME  = $user
                ZITADEL_DATABASE_POSTGRES_USER_PASSWORD  = $pass
            })
        Update-VaultFile "$dir/zitadel-login.env" ([ordered]@{
                ZITADEL_SESSION_COOKIE_SECRET = New-RandomBase62 43
            })
    }
    if (-not $script:initChanged) { Write-Say "$environment is complete; nothing changed" }
    if ($environment -ceq 'development' -and -not (Get-EnvValue $app 'POSTIT__IDENTITY_MAIL__SIGNING_KEY')) {
        Write-Say 'cargo xtask zitadel-bootstrap adds POSTIT__IDENTITY_MAIL__SIGNING_KEY once the stack is up'
    }
}

if ($command -ceq 'init') {
    Invoke-Init
    exit 0
}

# --- the archive ---

# POSTIT_7Z, else 7z or 7za on PATH, else the Windows installer's default location.
function Find-SevenZip {
    if ($env:POSTIT_7Z) {
        if (Get-Command $env:POSTIT_7Z -ErrorAction SilentlyContinue) { return $env:POSTIT_7Z }
        return ''
    }
    foreach ($candidate in @('7z', '7za')) {
        $found = Get-Command $candidate -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($found) { return $found.Source }
    }
    if (Test-Path -LiteralPath 'C:/Program Files/7-Zip/7z.exe') { return 'C:/Program Files/7-Zip/7z.exe' }
    return ''
}

$sevenZip = Find-SevenZip
if (-not $sevenZip) {
    Stop-Script '7-Zip is not installed: get it from https://www.7-zip.org/ (Linux: p7zip-full), or open !ref/vault.7z in the 7-Zip GUI as README.md describes'
}

# One line from standard input, not echoed on a console. The password then reaches 7-Zip on
# its standard input, never as an argument.
function Read-Password([string]$Prompt) {
    [Console]::Error.Write($Prompt)
    if ([Console]::IsInputRedirected) {
        $value = [Console]::In.ReadLine()
        [Console]::Error.WriteLine()
        if ($null -eq $value) { return '' }
        return $value.TrimEnd("`r")
    }
    $secure = Read-Host -AsSecureString
    return [Net.NetworkCredential]::new('', $secure).Password
}

# Runs 7-Zip with the password on its input; $true when it succeeds.
function Invoke-SevenZip([string]$Password, [string[]]$SevenZipArgs) {
    $Password | & $sevenZip @SevenZipArgs | Out-Null
    return $LASTEXITCODE -eq 0
}

# The extracted tree: the archive's own vault/ folder, or its top when it has none.
function Get-TreeRoot([string]$Dir) {
    if (Test-Path -LiteralPath "$Dir/$name" -PathType Container) { return "$Dir/$name" }
    return $Dir
}

function Invoke-Unpack {
    if (-not (Test-Path -LiteralPath $archive -PathType Leaf)) { Stop-Script "no archive at $archive" }
    New-Item -ItemType Directory -Force $vault | Out-Null
    if (-not $Force -and (Get-Files $vault).Count -gt 0) {
        Stop-Script "$vault already holds files; run ./vault.ps1 check to compare, or unpack -Force to overwrite them"
    }
    # Extracted next to the files (inside the git-ignored vault folder), then moved in.
    $staging = "$vault/.unpack.$PID"
    try {
        $password = Read-Password 'Vault password: '
        if (-not (Invoke-SevenZip $password @('x', "-o$staging", $archive))) {
            Stop-Script "7-Zip could not extract $archive (a wrong password?); $vault is unchanged"
        }
        $source = Get-TreeRoot $staging
        Get-ChildItem -LiteralPath $source -Force | Copy-Item -Destination $vault -Recurse -Force
    } finally {
        Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
    }
    Write-Say "unpacked into $vault"
}

# The files the current archive holds, relative to vault/, with forward slashes, .gitkeep left
# out. Its technical listing names each entry's path, then its attributes (D for a folder).
function Get-ArchiveFiles([string]$Password) {
    $listing = @($Password | & $sevenZip l -slt -ba $archive 2>$null)
    if ($LASTEXITCODE -ne 0) { Stop-Script "7-Zip could not list $archive; nothing was packed" }
    $path = ''
    foreach ($line in $listing) {
        if ($line -cmatch '^Path = (.*)$') {
            $path = $Matches[1].TrimEnd("`r") -replace '\\', '/'
        } elseif ($line -cmatch '^Attributes = (?!D)') {
            if ($path.StartsWith("$name/", [StringComparison]::Ordinal)) { $path = $path.Substring($name.Length + 1) }
            if ($path -cnotmatch '(^|/)\.gitkeep$') { $path }
        }
    }
}

function Invoke-Pack {
    if ((Get-Files $vault).Count -eq 0) { Stop-Script "nothing to pack: $vault holds no files" }
    if ((Test-Path -LiteralPath $archive -PathType Leaf) -and -not $NewPassword) {
        # 7-Zip takes any password for a new archive, so a typo would re-key the vault:
        # the password must open the current archive first.
        $password = Read-Password 'Vault password: '
        if (-not $password) { Stop-Script 'no password given; nothing was packed' }
        $password | & $sevenZip t $archive *> $null
        if ($LASTEXITCODE -ne 0) {
            Stop-Script "that password does not open $archive; nothing was packed (pack -NewPassword changes it on purpose)"
        }
        if (-not $Force) {
            $dropped = @(Get-ArchiveFiles $password | Where-Object { -not (Test-Path -LiteralPath "$vault/$_" -PathType Leaf) })
            if ($dropped.Count -gt 0) {
                [Console]::Error.WriteLine('vault: only the archive holds these files, and packing would drop them:')
                $dropped | ForEach-Object { [Console]::Error.WriteLine("  $_") }
                Stop-Script "nothing was packed; run ./vault.ps1 unpack -Force to get them back (it overwrites the files in $vault with the archive's), or pack -Force to drop them"
            }
        }
    } else {
        $password = Read-Password 'New vault password: '
        if (-not $password) { Stop-Script 'no password given; nothing was packed' }
        $again = Read-Password 'Repeat the new password: '
        if ($password -cne $again) { Stop-Script 'the two passwords did not match; nothing was packed' }
    }
    $tmp = "$archive.tmp.$PID.7z"
    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    $ok = $false
    try {
        # From the vault's parent, so every entry sits under vault/ in the archive.
        Push-Location -LiteralPath $parent
        try {
            $ok = Invoke-SevenZip $password @('a', '-p', '-mhe=on', '-xr!.gitkeep', $tmp, $name)
        } finally {
            Pop-Location
        }
        if ($ok) { Move-Item -LiteralPath $tmp -Destination $archive -Force }
    } finally {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
    if (-not $ok) { Stop-Script "7-Zip failed; $archive is unchanged" }
    Write-Say "packed $vault into $archive; commit it"
}

function Invoke-Check {
    if (-not (Test-Path -LiteralPath $archive -PathType Leaf)) { Stop-Script "no archive at $archive" }
    # Outside the repository and owner-only; TMPDIR first, as mktemp does.
    $base = if ($env:TMPDIR) { $env:TMPDIR } else { [IO.Path]::GetTempPath() }
    $tmp = (Join-Path $base "postit-vault-check.$([guid]::NewGuid().ToString('N'))") -replace '\\', '/'
    New-Item -ItemType Directory $tmp | Out-Null
    $differ = $false
    try {
        if ($IsWindows) {
            & icacls $tmp /inheritance:r /grant:r "${env:USERNAME}:(OI)(CI)F" | Out-Null
        } else {
            & chmod 700 $tmp
        }
        $password = Read-Password 'Vault password: '
        if (-not (Invoke-SevenZip $password @('x', "-o$tmp", $archive))) {
            Stop-Script "7-Zip could not extract $archive (a wrong password?)"
        }
        $a = Get-TreeRoot $tmp
        $files = @(@(Get-Files $a) + @(Get-Files $vault) | Sort-Object -Unique -CaseSensitive)
        foreach ($file in $files) {
            if (-not (Test-Path -LiteralPath "$a/$file" -PathType Leaf)) {
                [Console]::Out.WriteLine("only in ${vault}: $file")
                $differ = $true
            } elseif (-not (Test-Path -LiteralPath "$vault/$file" -PathType Leaf)) {
                [Console]::Out.WriteLine("only in the archive: $file")
                $differ = $true
            } elseif ((Get-FileHash -LiteralPath "$a/$file" -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath "$vault/$file" -Algorithm SHA256).Hash) {
                [Console]::Out.WriteLine("changed: $file")
                $differ = $true
            }
        }
    } finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
    if ($differ) {
        Write-Say "the archive and $vault differ; ./vault.ps1 pack to update the archive"
        exit 2
    }
    Write-Say "the archive matches $vault"
}

switch -CaseSensitive ($command) {
    'unpack' { Invoke-Unpack }
    'pack' { Invoke-Pack }
    'check' { Invoke-Check }
}
exit 0

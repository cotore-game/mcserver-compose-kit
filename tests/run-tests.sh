#!/usr/bin/env bash
set -Eeuo pipefail

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../libexec/mcserver-kit/create-server.sh
# The computed repository path is intentional.
# shellcheck disable=SC1091
source "${REPO_ROOT}/libexec/mcserver-kit/create-server.sh"

tests_run=0
tests_skipped=0
TEST_TEMP_DIR=''

cleanup() {
  if [[ -n "$TEST_TEMP_DIR" ]]; then
    rm -rf -- "$TEST_TEMP_DIR"
  fi
}

assert_equal() {
  local expected="$1"
  local actual="$2"
  local description="$3"

  tests_run=$((tests_run + 1))
  if [[ "$actual" != "$expected" ]]; then
    printf 'FAIL: %s\n  expected: %q\n  actual:   %q\n' \
      "$description" "$expected" "$actual" >&2
    return 1
  fi
}

assert_fails() {
  local description="$1"
  shift

  tests_run=$((tests_run + 1))
  if "$@" >/dev/null 2>&1; then
    printf 'FAIL: %s（失敗するはずの処理が成功しました）\n' "$description" >&2
    return 1
  fi
}

test_version_resolution() {
  assert_equal 'itzg/minecraft-server:java17' "$(resolve_minecraft_image '1.18' auto)" '1.18 uses Java 17'
  assert_equal 'itzg/minecraft-server:java17' "$(resolve_minecraft_image '1.20.4' auto)" '1.20.4 uses Java 17'
  assert_equal 'itzg/minecraft-server:java21' "$(resolve_minecraft_image '1.20.5' auto)" '1.20.5 uses Java 21'
  assert_equal 'itzg/minecraft-server:java21' "$(resolve_minecraft_image '1.21' auto)" '1.21 uses Java 21'
  assert_equal 'itzg/minecraft-server:java21' "$(resolve_minecraft_image '1.21.10' auto)" '1.21.10 uses Java 21'
  assert_equal 'itzg/minecraft-server:java25' "$(resolve_minecraft_image '26.2' auto)" '26.2 uses Java 25'
  assert_equal 'itzg/minecraft-server:java25' "$(resolve_minecraft_image 'LATEST' auto)" 'LATEST uses Java 25'
  assert_equal 'itzg/minecraft-server:java-custom' "$(resolve_minecraft_image '1.21' java-custom)" 'configured image tag overrides auto detection'
  # The single-quoted script is intentional so the child shell expands $1.
  # shellcheck disable=SC2016
  assert_fails 'unknown versions are rejected in auto mode' \
    bash -c 'source "$1"; resolve_minecraft_image "1.17.1" auto' _ "${REPO_ROOT}/libexec/mcserver-kit/create-server.sh"
}

test_locales() {
  local english_help
  local japanese_help
  local language_file="${TEST_TEMP_DIR}/language-preference"

  python3 "${REPO_ROOT}/scripts/validate-locales.py" "${REPO_ROOT}/share/mcserver-kit/locales" >/dev/null
  tests_run=$((tests_run + 1))

  english_help="$(bash "${REPO_ROOT}/mcserver-kit" --lang en --help)"
  japanese_help="$(bash "${REPO_ROOT}/mcserver-kit" --lang ja --help)"
  assert_equal 'present' "$(grep -q 'Create a new server interactively' <<<"$english_help" && printf present)" 'English help is loaded from the locale catalog'
  assert_equal 'present' "$(grep -q '対話形式で新しいサーバーを作成' <<<"$japanese_help" && printf present)" 'Japanese help is loaded from the locale catalog'
  assert_equal 'present' "$(grep -q '管理対象サーバーと状態' <<<"$japanese_help" && printf present)" 'server management help is translated'

  english_help="$(LANG=ja_JP.UTF-8 MCSERVER_KIT_LANGUAGE_FILE="$language_file" bash "${REPO_ROOT}/mcserver-kit" --help)"
  assert_equal 'present' "$(grep -q 'Create a new server interactively' <<<"$english_help" && printf present)" 'English is the default regardless of LANG'

  MCSERVER_KIT_LANGUAGE_FILE="$language_file" bash "${REPO_ROOT}/mcserver-kit" lang --ja >/dev/null
  japanese_help="$(MCSERVER_KIT_LANGUAGE_FILE="$language_file" bash "${REPO_ROOT}/mcserver-kit" --help)"
  assert_equal 'ja' "$(cat "$language_file")" 'the language command persists Japanese'
  assert_equal 'present' "$(grep -q '対話形式で新しいサーバーを作成' <<<"$japanese_help" && printf present)" 'the persisted language is used by later commands'

  MCSERVER_KIT_LANGUAGE_FILE="$language_file" bash "${REPO_ROOT}/mcserver-kit" lang --en >/dev/null
  assert_equal 'en' "$(cat "$language_file")" 'the language command persists English'
}

test_locale_fallback() {
  local locale_root="${TEST_TEMP_DIR}/locale-fallback"
  local validation_log="${locale_root}/validation.log"
  local output
  mkdir -p "${locale_root}/locales"
  cat >"${locale_root}/locales/en.json" <<'JSON'
{"translated": "English", "new_key": "English fallback"}
JSON
  cat >"${locale_root}/locales/de.json" <<'JSON'
{"translated": "Deutsch"}
JSON

  output="$(MCSERVER_KIT_ROOT="$REPO_ROOT" MCSERVER_KIT_SHARE_DIR="$locale_root" MCSERVER_KIT_LANG=de \
    bash -c 'source "$1"; load_messages; printf "%s|%s" "$(tr translated)" "$(tr new_key)"' \
      _ "${REPO_ROOT}/libexec/mcserver-kit/i18n.sh")"
  assert_equal 'Deutsch|English fallback' "$output" 'missing translation keys fall back to English'
  python3 "${REPO_ROOT}/scripts/validate-locales.py" "${locale_root}/locales" 2>"$validation_log" >/dev/null
  assert_equal 'present' "$(grep -q 'missing keys use English fallback: new_key' "$validation_log" && printf present)" \
    'locale validation reports missing translations without failing'

  MCSERVER_KIT_LANG=en bash -c 'source "$1"; load_messages; tr update.up_to_date v1.1.3' \
    _ "${REPO_ROOT}/libexec/mcserver-kit/i18n.sh" >"${locale_root}/newline"
  assert_equal '10' "$(tail -c 1 "${locale_root}/newline" | od -An -tu1 | tr -d ' ')" \
    'locale messages preserve their final newline'
}

test_server_raw_listing() {
  local temp_dir="$1"
  local root="${temp_dir}/raw-list/servers"
  local fake_bin="${temp_dir}/raw-list/bin"
  local config_file="${temp_dir}/raw-list/config.yml"
  local output
  mkdir -p "${root}/alpha" "${root}/beta" "$fake_bin"
  : >"${root}/alpha/compose.yaml"
  : >"${root}/beta/compose.yaml"
  cat >"$config_file" <<CONFIG
paths:
  server_root: "$root"
CONFIG
  cat >"${fake_bin}/docker" <<'DOCKER'
#!/usr/bin/env bash
if [[ "$*" != 'compose ps -a --format json' ]]; then exit 2; fi
case "$PWD" in
  */alpha) printf '{"Service":"minecraft","State":"running"}\n' ;;
  */beta) printf '[]\n' ;;
esac
DOCKER
  chmod +x "${fake_bin}/docker"
  output="$(PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=ja MCSERVER_KIT_CONFIG="$config_file" \
    bash "${REPO_ROOT}/mcserver-kit" list --raw)"
  assert_equal $'alpha\trunning\nbeta\tabsent' "$output" 'raw listing reports each server once in a stable machine-readable format'
  output="$(PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    bash "${REPO_ROOT}/mcserver-kit" list)"
  assert_equal 'present' "$(grep -q 'alpha' <<<"$output" && grep -q 'beta' <<<"$output" && printf present)" \
    'human-readable listing remains available'
  assert_fails 'raw listing rejects unknown options' \
    env PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
      bash "${REPO_ROOT}/mcserver-kit" list --unknown
}

test_installer_version_selection() {
  local installer_output

  installer_output="$(MCSERVER_KIT_INSTALLER_SKIP_MAIN=true bash -c '
    source "$1"
    VERSION=latest
    parse_arguments --version 0.2.0
    printf "%s\n" "$VERSION"
    release_download_base
  ' _ "${REPO_ROOT}/install.sh")"
  assert_equal $'v0.2.0\nhttps://github.com/cotore-game/mcserver-compose-kit/releases/download/v0.2.0' \
    "$installer_output" 'installer accepts a pinned release version'

  # The child shell intentionally expands $1.
  # shellcheck disable=SC2016
  assert_fails 'installer rejects invalid release versions' \
    env MCSERVER_KIT_INSTALLER_SKIP_MAIN=true bash -c \
      'source "$1"; parse_arguments --version latest-main' _ "${REPO_ROOT}/install.sh"

  installer_output="$(bash -s -- --help <"${REPO_ROOT}/install.sh")"
  assert_equal 'present' "$(grep -q -- '--version VERSION' <<<"$installer_output" && printf present)" \
    'installer can run from a pipe without BASH_SOURCE errors'
}

test_update_check() {
  local temp_dir="$1"
  local fake_bin="${temp_dir}/update/bin"
  local cache_dir="${temp_dir}/update/cache"
  local curl_count="${temp_dir}/update/curl-count"
  local fake_root="${temp_dir}/update/fake-root"
  local install_log="${temp_dir}/update/install-log"
  local output

  mkdir -p "$fake_bin"
  cat >"${fake_bin}/curl" <<'CURL'
#!/usr/bin/env bash
printf x >>"$MCSERVER_KIT_TEST_CURL_COUNT"
printf '%s' "$MCSERVER_KIT_TEST_LATEST_URL"
CURL
  chmod +x "${fake_bin}/curl"

  output="$(PATH="${fake_bin}:$PATH" MCSERVER_KIT_CURRENT_VERSION=1.1.0 \
    MCSERVER_KIT_UPDATE_CACHE_DIR="$cache_dir" MCSERVER_KIT_TEST_CURL_COUNT="$curl_count" \
    bash "${REPO_ROOT}/libexec/mcserver-kit/update.sh" --cached-only-quiet)"
  assert_equal '' "$output" 'dashboard check is empty before a cache exists'
  assert_equal 'absent' "$([[ ! -e "$curl_count" ]] && printf absent)" \
    'dashboard check does not fetch a missing cache synchronously'

  output="$(PATH="${fake_bin}:$PATH" \
    MCSERVER_KIT_CURRENT_VERSION=1.1.0 \
    MCSERVER_KIT_UPDATE_CACHE_DIR="$cache_dir" \
    MCSERVER_KIT_TEST_CURL_COUNT="$curl_count" \
    MCSERVER_KIT_TEST_LATEST_URL='https://github.com/cotore-game/mcserver-compose-kit/releases/tag/v1.1.1' \
    MCSERVER_KIT_LANG=en \
    bash "${REPO_ROOT}/libexec/mcserver-kit/update.sh" check)"
  assert_equal 'Update available: v1.1.0 -> v1.1.1' "$output" 'explicit update checks compare the installed and latest releases'

  output="$(PATH="${fake_bin}:$PATH" \
    MCSERVER_KIT_CURRENT_VERSION=1.1.0 \
    MCSERVER_KIT_UPDATE_CACHE_DIR="$cache_dir" \
    MCSERVER_KIT_TEST_CURL_COUNT="$curl_count" \
    MCSERVER_KIT_TEST_LATEST_URL='https://example.invalid/should-not-be-fetched' \
    bash "${REPO_ROOT}/libexec/mcserver-kit/update.sh" --cached-quiet)"
  assert_equal 'v1.1.1' "$output" 'automatic checks reuse a fresh cached release'
  assert_equal '1' "$(wc -c <"$curl_count" | tr -d ' ')" 'a fresh update cache avoids another network request'
  assert_equal '600' "$(stat -c '%a' "${cache_dir}/update-check")" 'the update cache is private'

  output="$(PATH="${fake_bin}:$PATH" MCSERVER_KIT_CURRENT_VERSION=1.1.0 \
    MCSERVER_KIT_UPDATE_CACHE_DIR="$cache_dir" MCSERVER_KIT_TEST_CURL_COUNT="$curl_count" \
    bash "${REPO_ROOT}/libexec/mcserver-kit/update.sh" --cached-only-quiet)"
  assert_equal 'v1.1.1' "$output" 'dashboard displays an available cached release'
  assert_equal '1' "$(wc -c <"$curl_count" | tr -d ' ')" 'dashboard does not repeat the network request'

  output="$(PATH="${fake_bin}:$PATH" \
    MCSERVER_KIT_CURRENT_VERSION=1.1.1 \
    MCSERVER_KIT_UPDATE_CACHE_DIR="${temp_dir}/update/current-cache" \
    MCSERVER_KIT_TEST_CURL_COUNT="$curl_count" \
    MCSERVER_KIT_TEST_LATEST_URL='https://github.com/cotore-game/mcserver-compose-kit/releases/tag/v1.1.1' \
    MCSERVER_KIT_LANG=en \
    bash "${REPO_ROOT}/libexec/mcserver-kit/update.sh" check)"
  assert_equal 'v1.1.1 is up to date.' "$output" 'update checks report when the installed release is current'

  MCSERVER_KIT_CURRENT_VERSION=1.1.2 \
    MCSERVER_KIT_UPDATE_CACHE_DIR="${temp_dir}/update/newer-cache" \
    MCSERVER_KIT_TEST_CURL_COUNT="$curl_count" \
    MCSERVER_KIT_TEST_LATEST_URL='https://github.com/cotore-game/mcserver-compose-kit/releases/tag/v1.1.1' \
    PATH="${fake_bin}:$PATH" \
    bash "${REPO_ROOT}/libexec/mcserver-kit/update.sh" --cached-quiet >"${temp_dir}/update/newer-output"
  assert_equal 'empty' "$([[ ! -s "${temp_dir}/update/newer-output" ]] && printf empty)" 'automatic checks do not offer an older release'

  printf '1\nv1.1.1\n' >"${cache_dir}/update-check"
  output="$(PATH="${fake_bin}:$PATH" MCSERVER_KIT_CURRENT_VERSION=1.1.0 \
    MCSERVER_KIT_UPDATE_CACHE_DIR="$cache_dir" MCSERVER_KIT_TEST_CURL_COUNT="$curl_count" \
    bash "${REPO_ROOT}/libexec/mcserver-kit/update.sh" --cached-only-quiet)"
  assert_equal '' "$output" 'dashboard ignores an expired cache without waiting for refresh'
  assert_equal '3' "$(wc -c <"$curl_count" | tr -d ' ')" 'expired dashboard cache does not trigger a network request'

  mkdir -p "$fake_root"
  printf '1.1.0\n' >"${fake_root}/VERSION"
  cat >"${fake_root}/install.sh" <<'INSTALLER'
#!/usr/bin/env bash
printf '%s|%s\n' "${MCSERVER_KIT_FORCE_RELEASE_DOWNLOAD:-false}" "$*" >"$MCSERVER_KIT_TEST_INSTALL_LOG"
INSTALLER
  PATH="${fake_bin}:$PATH" \
    MCSERVER_KIT_ROOT="$fake_root" \
    MCSERVER_KIT_SHARE_DIR="${REPO_ROOT}/share/mcserver-kit" \
    MCSERVER_KIT_UPDATE_CACHE_DIR="${temp_dir}/update/install-cache" \
    MCSERVER_KIT_TEST_CURL_COUNT="$curl_count" \
    MCSERVER_KIT_TEST_LATEST_URL='https://github.com/cotore-game/mcserver-compose-kit/releases/tag/v1.1.1' \
    MCSERVER_KIT_TEST_INSTALL_LOG="$install_log" \
    MCSERVER_KIT_LANG=en \
    bash "${REPO_ROOT}/libexec/mcserver-kit/update.sh" --yes >/dev/null
  assert_equal 'true|--version v1.1.1' "$(cat "$install_log")" 'confirmed updates force installation from the selected release'
}

test_setup_gate() {
  local temp_dir="$1"
  local config_file="${temp_dir}/setup-gate/config.yml"
  local template_dir="${temp_dir}/setup-gate/templates"

  mkdir -p "$template_dir"
  cat >"$config_file" <<'CONFIG'
setup:
  completed: false
CONFIG
  assert_fails 'server creation is blocked until setup completes' \
    env MCSERVER_KIT_CONFIG="$config_file" \
      MCSERVER_KIT_MCID_TEMPLATE_DIR="$template_dir" \
      bash "${REPO_ROOT}/libexec/mcserver-kit/create-server.sh"
}

test_input_normalization() {
  assert_equal '8G' "$(normalize_memory '8')" 'plain memory values mean GiB'
  assert_equal '8192M' "$(normalize_memory '8192m')" 'memory suffix is normalized'
  assert_fails 'invalid memory values are rejected' normalize_memory 'eight'
  assert_equal '/mnt/c/Maps/a.zip' "$(windows_to_wsl_path 'C:\Maps\a.zip')" 'Windows paths are converted to WSL paths'
  assert_equal '/mnt/d/My Maps/world' "$(windows_to_wsl_path '"D:\My Maps\world"')" 'quoted Windows paths preserve spaces'
}

test_world_discovery() {
  local temp_dir="$1"
  local direct_world="${temp_dir}/direct-world"
  local distribution="${temp_dir}/distribution"
  local nested_world="${distribution}/map-folder"
  local ambiguous="${temp_dir}/ambiguous"

  mkdir -p "${direct_world}" "${nested_world}/data" "${nested_world}/resourcepacks"
  : >"${direct_world}/level.dat"
  : >"${nested_world}/level.dat"
  : >"${distribution}/readme.txt"

  assert_equal "$direct_world" "$(resolve_world_source "$direct_world")" 'a direct world root is detected'
  assert_equal "$nested_world" "$(resolve_world_source "$distribution")" 'a world nested under a distribution folder is detected'

  mkdir -p "${ambiguous}/one" "${ambiguous}/two"
  : >"${ambiguous}/one/level.dat"
  : >"${ambiguous}/two/level.dat"
  assert_fails 'multiple world roots require an explicit selection' resolve_world_source "$ambiguous"
}

test_saved_version_detection() {
  local temp_dir="$1"
  local world_root="${temp_dir}/versioned-world"
  local archive="${temp_dir}/versioned-world.zip"

  if ! command -v python3 >/dev/null 2>&1; then
    tests_skipped=$((tests_skipped + 2))
    printf 'SKIP: saved version detection（python3 is not installed）\n'
    return
  fi

  mkdir -p "$world_root"
  python3 - "$world_root" "$archive" <<'PYTHON'
import gzip
import struct
import sys
import zipfile
from pathlib import Path

world_root = Path(sys.argv[1])
archive_path = Path(sys.argv[2])

def nbt_string(value: str) -> bytes:
    encoded = value.encode("utf-8")
    return struct.pack(">H", len(encoded)) + encoded

nbt = b"".join([
    b"\x0a\x00\x00",                  # unnamed root compound
    b"\x0a" + nbt_string("Data"),     # Data compound
    b"\x0a" + nbt_string("Version"),  # Version compound
    b"\x08" + nbt_string("Name") + nbt_string("1.21.4"),
    b"\x00\x00\x00",                 # end Version, Data, root
])

level_dat = world_root / "level.dat"
level_dat.write_bytes(gzip.compress(nbt))
with zipfile.ZipFile(archive_path, "w") as archive:
    archive.write(level_dat, "distribution/map-folder/level.dat")
    archive.writestr("distribution/readme.txt", "read me")
PYTHON

  assert_equal '1.21.4' "$(detect_world_version "$world_root")" 'Version.Name is read from a world folder'
  assert_equal '1.21.4' "$(detect_world_version "$archive")" 'Version.Name is read from a nested ZIP world'
}

test_read_only_world_import() {
  local source_path="$1/read-only-world" destination="$1/writable-world"
  mkdir -p "${source_path}/region"
  touch "${source_path}/level.dat" "${source_path}/region/r.0.0.mca"
  chmod 444 "${source_path}/region/r.0.0.mca"
  copy_world "$source_path" "$destination"
  assert_equal 644 "$(stat -c %a "${destination}/region/r.0.0.mca")" 'the copied region is writable by its owner'
  assert_equal 444 "$(stat -c %a "${source_path}/region/r.0.0.mca")" 'the source region retains its permissions'
}

test_create_start_failure() {
  local target="$1/failed-start" output result=0
  mkdir -p "$target"
  # Called indirectly by start_created_server in the sourced creation script.
  # shellcheck disable=SC2329
  docker() {
    case "$*" in
      'compose up -d') printf 'Unhealthy container\n' >&2; return 17 ;;
      'compose ps') printf 'Container status\n' ;;
    esac
  }
  output="$(start_created_server "$target" 2>&1)" || result=$?
  unset -f docker
  assert_equal 1 "$result" 'a failed Compose startup returns an error'
  assert_equal present "$([[ "$output" == *Unhealthy\ container* ]] && printf present)" 'startup output preserves the Compose error'
  assert_equal present "$([[ "$output" == *docker\ compose\ logs* ]] && printf present)" 'startup failure tells the user how to see logs'
  assert_equal absent "$([[ "$output" != *起動処理が完了* ]] && printf absent)" 'startup failure never reports success'
}

test_nested_zip_import() {
  local temp_dir="$1"
  local archive_source="${temp_dir}/archive-source"
  local world_root="${archive_source}/a/map-folder"
  local archive="${temp_dir}/a.zip"
  local destination="${temp_dir}/copied-world"

  if ! command -v zip >/dev/null 2>&1; then
    tests_skipped=$((tests_skipped + 1))
    printf 'SKIP: nested ZIP import（zip command is not installed）\n'
    return
  fi

  mkdir -p "${world_root}/data" "${world_root}/resourcepacks"
  : >"${archive_source}/a/readme.txt"
  : >"${world_root}/level.dat"
  chmod 444 "${world_root}/level.dat"

  (cd "$archive_source" && zip -qr "$archive" a)
  copy_world "$archive" "$destination"

  assert_equal 'present' "$([[ -f "${destination}/level.dat" ]] && printf present)" 'a nested world is extracted from a ZIP'
  assert_equal 644 "$(stat -c %a "${destination}/level.dat")" 'the extracted world file is writable by its owner'
  assert_equal 'present' "$([[ -d "${destination}/data" ]] && printf present)" 'the world data directory is preserved'
  assert_equal 'absent' "$([[ ! -f "${destination}/readme.txt" ]] && printf absent)" 'distribution files outside the world root are excluded'
}

test_creation_flow() {
  local temp_dir="$1"
  local world_root="${temp_dir}/integration-world"
  local server_root="${temp_dir}/servers"
  local config_file="${temp_dir}/config.yml"
  local output_log="${temp_dir}/creation.log"
  local target="${server_root}/spec-server"

  if ! docker compose version >/dev/null 2>&1; then
    tests_skipped=$((tests_skipped + 4))
    printf 'SKIP: creation flow（docker compose is not installed）\n'
    return
  fi

  mkdir -p "$world_root"
  : >"${world_root}/level.dat"
  cat >"$config_file" <<CONFIG
setup:
  completed: true
owner:
  minecraft_id: "TestOwner"
minecraft:
  accept_eula: true
paths:
  server_root: "$server_root"
defaults:
  minecraft_version: "1.21"
  java_memory: "2G"
  start_after_creation: false
access:
  whitelist_enabled: false
  ops_enabled: false
playit:
  enabled: false
docker:
  java_image_tag: "auto"
ui:
  windows_dialogs: false
CONFIG

  if ! printf '%s\n' \
    'spec-server' '' "$world_root" '' '' '' '' '' '' '' |
    MCSERVER_KIT_CONFIG="$config_file" \
      bash "${REPO_ROOT}/libexec/mcserver-kit/create-server.sh" >"$output_log" 2>&1; then
    cat "$output_log" >&2
    return 1
  fi

  assert_equal 'present' "$([[ -f "${target}/compose.yaml" ]] && printf present)" 'the creation flow writes compose.yaml'
  assert_equal 'present' "$([[ -f "${target}/.env" ]] && printf present)" 'the creation flow writes .env'
  assert_equal 'present' "$([[ -f "${target}/server.env" ]] && printf present)" 'the creation flow writes unified Minecraft settings'
  assert_equal 'present' "$(grep -q '^    env_file:$' "${target}/compose.yaml" && printf present)" 'Compose loads unified Minecraft settings'
  assert_equal 'survival' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-key-get "${target}/data/server.properties" gamemode)" 'new servers default to survival mode in server.properties'
  assert_equal 'properties' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" source-mode "$target")" 'new servers use properties without a migration step'
  assert_equal 'absent' "$(! grep -q '^MODE=' "${target}/server.env" && printf absent)" 'new servers have no duplicate game mode environment setting'
  assert_equal 'absent' "$(! grep -q '^      LEVEL:' "${target}/compose.yaml" && printf absent)" 'world selection is stored in properties instead of Compose'
  assert_equal 'present' "$([[ -f "${target}/data/world/level.dat" ]] && printf present)" 'the creation flow copies the world'
  assert_equal 'present' "$(grep -q '\[5/5\].*Docker Compose設定を検証' "$output_log" && printf present)" 'the creation flow reports Compose validation progress'
}

test_local_installation() {
  local temp_dir="$1"
  local install_dir="${temp_dir}/install/share"
  local config_dir="${temp_dir}/install/config"
  local bin_dir="${temp_dir}/install/bin"
  local fake_bin="${temp_dir}/install/fake-bin"
  local install_log="${temp_dir}/install/install.log"
  local shell_rc="${temp_dir}/install/bashrc"
  local update_cache="${temp_dir}/install/cache"
  local installed_help repo_version

  repo_version="$(head -n 1 "${REPO_ROOT}/VERSION")"

  mkdir -p "$fake_bin"
  ln -s /usr/bin/true "${fake_bin}/unzip"

  PATH="${fake_bin}:$PATH" \
    MCSERVER_KIT_INSTALL_DIR="$install_dir" \
    MCSERVER_KIT_CONFIG_DIR="$config_dir" \
    MCSERVER_KIT_BIN_DIR="$bin_dir" \
    MCSERVER_KIT_SHELL_RC="$shell_rc" \
    bash "${REPO_ROOT}/install.sh" >"$install_log"

  assert_equal 'present' "$([[ -x "${bin_dir}/mcserver-kit" ]] && printf present)" 'the installer creates the launcher'
  installed_help="$("${bin_dir}/mcserver-kit" --help)"
  assert_equal 'present' "$(grep -q 'mcserver-kit setup' <<<"$installed_help" && printf present)" 'the installed launcher exposes subcommand help'
  assert_equal "$repo_version" "$("${bin_dir}/mcserver-kit" --version | awk '{print $2}')" 'the installed launcher reports its version'
  assert_equal 'present' "$([[ -f "${config_dir}/config.yml" ]] && printf present)" 'the installer creates the initial config'
  assert_equal 'present' "$([[ -f "${install_dir}/libexec/mcserver-kit/windows-dialog.ps1" ]] && printf present)" 'the installer includes the Windows dialog helper'
  assert_equal 'present' "$([[ -x "${install_dir}/libexec/mcserver-kit/lang.sh" ]] && printf present)" 'the installer includes the language command'
  assert_equal 'present' "$([[ -x "${install_dir}/libexec/mcserver-kit/server-manager.sh" ]] && printf present)" 'the installer includes the server manager'
  assert_equal 'present' "$([[ -x "${install_dir}/libexec/mcserver-kit/server-properties-tui.sh" ]] && printf present)" 'the installer includes the properties TUI'
  assert_equal 'present' "$([[ -x "${install_dir}/libexec/mcserver-kit/home-tui.sh" ]] && printf present)" 'the installer includes the home dashboard'
  assert_equal 'present' "$([[ -x "${install_dir}/libexec/mcserver-kit/update.sh" ]] && printf present)" 'the installer includes the update command'
  assert_equal 'present' "$([[ -f "${install_dir}/README-JA.md" ]] && printf present)" 'the installer includes the Japanese README'
  assert_equal 'present' "$([[ -f "${install_dir}/CONTRIBUTING.md" ]] && printf present)" 'the installer includes the contribution guide'
  assert_equal 'present' "$([[ -x "${install_dir}/libexec/mcserver-kit/server-config.py" ]] && printf present)" 'the installer includes the unified server settings editor'
  assert_equal 'en' "$(cat "${config_dir}/language")" 'the installer defaults to English'
  assert_equal '1' "$(grep -Fxc '# >>> mcserver-kit PATH >>>' "$shell_rc")" 'the installer registers one managed PATH block'
  assert_equal 'present' "$(grep -q 'mcserver-kit setup' "$install_log" && printf present)" 'the installer instructs the user to run setup'
  assert_equal 'present' "$(grep -Fq "mcserver-kit ${repo_version}" "$install_log" && printf present)" 'the installer shows the installed version'
  assert_equal 'absent' "$(! grep -q '初回セットアップを開始' "$install_log" && printf absent)" 'the installer does not start setup automatically'

  printf '\n# preserve-on-update\n' >>"${config_dir}/config.yml"
  : >"${install_dir}/new-minecraft-server.sh"
  mkdir -p "${install_dir}/scripts" "${install_dir}/locales"
  : >"${install_dir}/scripts/server-property.py"
  PATH="${fake_bin}:$PATH" \
    MCSERVER_KIT_INSTALL_DIR="$install_dir" \
    MCSERVER_KIT_CONFIG_DIR="$config_dir" \
    MCSERVER_KIT_BIN_DIR="$bin_dir" \
    MCSERVER_KIT_SHELL_RC="$shell_rc" \
    bash "${REPO_ROOT}/install.sh" >>"$install_log"
  assert_equal 'present' "$(grep -q 'preserve-on-update' "${config_dir}/config.yml" && printf present)" 'updating preserves config.yml'
  assert_equal '1' "$(grep -Fxc '# >>> mcserver-kit PATH >>>' "$shell_rc")" 'updating does not duplicate the PATH block'
  assert_equal 'absent' "$([[ ! -e "${install_dir}/scripts/server-property.py" ]] && printf absent)" 'updating removes the obsolete scripts directory'
  assert_equal 'absent' "$([[ ! -e "${install_dir}/new-minecraft-server.sh" ]] && printf absent)" 'updating removes obsolete flat-layout commands'

  mkdir -p "$update_cache"
  : >"${update_cache}/update-check"
  MCSERVER_KIT_UPDATE_CACHE_DIR="$update_cache" "${bin_dir}/mcserver-kit" uninstall >>"$install_log"
  assert_equal 'absent' "$([[ ! -d "$install_dir" ]] && printf absent)" 'the uninstaller removes installed program files'
  assert_equal 'present' "$([[ -f "${config_dir}/config.yml" ]] && printf present)" 'the uninstaller preserves config by default'
  assert_equal 'absent' "$(! grep -q 'mcserver-kit PATH' "$shell_rc" && printf absent)" 'the uninstaller removes its managed PATH block'
  assert_equal 'absent' "$([[ ! -e "${update_cache}/update-check" ]] && printf absent)" 'the uninstaller removes the toolkit update cache'
}

test_home_dashboard() {
  local temp_dir="$1"
  local repo_version next_version major minor patch
  local config_file="${temp_dir}/home/config.yml"
  local fake_bin="${temp_dir}/home/bin"
  local whiptail_log="${temp_dir}/home/whiptail.log"
  local update_cache="${temp_dir}/home/update-cache"
  local output

  repo_version="$(head -n 1 "${REPO_ROOT}/VERSION")"
  IFS=. read -r major minor patch <<<"$repo_version"
  next_version="v${major}.${minor}.$((patch + 1))"

  mkdir -p "$fake_bin"
  cat >"$config_file" <<CONFIG
paths:
  server_root: "${temp_dir}/home/servers"
CONFIG
  cat >"${fake_bin}/whiptail" <<'WHIPTAIL'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$MCSERVER_KIT_TEST_WHIPTAIL_LOG"
printf 'exit' >&2
WHIPTAIL
  chmod +x "${fake_bin}/whiptail"
  mkdir -p "$update_cache"
  printf '%s\n%s\n' "$(date +%s)" "$next_version" >"${update_cache}/update-check"
  output="$(MCSERVER_KIT_CURRENT_VERSION="$repo_version" MCSERVER_KIT_UPDATE_CACHE_DIR="$update_cache" \
    bash "${REPO_ROOT}/libexec/mcserver-kit/update.sh" --cached-quiet)"
  assert_equal "$next_version" "$output" 'the dashboard fixture contains a newer cached release'

  output="$(MCSERVER_KIT_LANG=en bash "${REPO_ROOT}/mcserver-kit")"
  assert_equal 'present' "$(grep -q 'mcserver-kit home' <<<"$output" && printf present)" 'non-interactive no-argument use shows help instead of starting creation'

  PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    MCSERVER_KIT_CURRENT_VERSION="$repo_version" MCSERVER_KIT_UPDATE_CACHE_DIR="$update_cache" \
    MCSERVER_KIT_TUI_TEST=true MCSERVER_KIT_TEST_WHIPTAIL_LOG="$whiptail_log" \
    bash "${REPO_ROOT}/mcserver-kit" home
  assert_equal 'present' "$(grep -q -- '--backtitle mcserver-kit' "$whiptail_log" && printf present)" 'the home command opens the interactive dashboard'
  assert_equal 'present' "$(grep -q 'servers Servers' "$whiptail_log" && printf present)" 'the dashboard exposes server management'
  assert_equal 'present' "$(grep -Fq "Update available: $next_version" "$whiptail_log" && printf present)" 'the dashboard announces a newer cached release'
}

test_home_background_update() {
  local temp_dir="$1"
  local root="${temp_dir}/home-background"
  local fake_bin="${root}/bin"
  local config_file="${root}/config.yml"
  local cache_dir="${root}/cache"
  local menu_log="${root}/menu.log"
  local start_ms elapsed_ms
  mkdir -p "$fake_bin"
  cat >"$config_file" <<CONFIG
paths:
  server_root: "${root}/servers"
CONFIG
  cat >"${fake_bin}/whiptail" <<'WHIPTAIL'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$MCSERVER_KIT_TEST_MENU_LOG"
printf exit >&2
WHIPTAIL
  cat >"${fake_bin}/curl" <<'CURL'
#!/usr/bin/env bash
sleep 2
printf '%s' 'https://github.com/cotore-game/mcserver-compose-kit/releases/tag/v1.1.1'
CURL
  chmod +x "${fake_bin}/whiptail" "${fake_bin}/curl"

  start_ms="$(date +%s%3N)"
  PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    MCSERVER_KIT_CURRENT_VERSION=1.1.0 MCSERVER_KIT_UPDATE_CACHE_DIR="$cache_dir" \
    MCSERVER_KIT_TEST_MENU_LOG="$menu_log" MCSERVER_KIT_TUI_TEST=true \
    bash "${REPO_ROOT}/mcserver-kit" home
  elapsed_ms=$(($(date +%s%3N) - start_ms))
  tests_run=$((tests_run + 1))
  if ((elapsed_ms >= 1500)); then
    printf 'FAIL: home waited %s ms for background update\n' "$elapsed_ms" >&2
    return 1
  fi
  assert_equal 'absent' "$(grep -Fq 'Update available:' "$menu_log" && printf present || printf absent)" \
    'home displays immediately without a new release cache'
  sleep 2.3
  assert_equal 'v1.1.1' "$(sed -n '2p' "${cache_dir}/update-check")" \
    'background check refreshes the release cache'
  PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    MCSERVER_KIT_CURRENT_VERSION=1.1.0 MCSERVER_KIT_UPDATE_CACHE_DIR="$cache_dir" \
    MCSERVER_KIT_TEST_MENU_LOG="$menu_log" MCSERVER_KIT_TUI_TEST=true \
    bash "${REPO_ROOT}/mcserver-kit" home
  assert_equal 'present' "$(grep -Fq 'Update available: v1.1.1' "$menu_log" && printf present)" \
    'next home redraw displays the refreshed release'
}

test_home_screen_transition_after_current_update() {
  local temp_dir="$1" repo_version
  local config_file="${temp_dir}/home-transition/config.yml"
  local fake_bin="${temp_dir}/home-transition/bin"
  local event_log="${temp_dir}/home-transition/events.log"
  local menu_count="${temp_dir}/home-transition/menu-count"
  local output
  repo_version="$(head -n 1 "${REPO_ROOT}/VERSION")"
  mkdir -p "$fake_bin"
  cat >"$config_file" <<CONFIG
paths:
  server_root: "${temp_dir}/home-transition/servers"
CONFIG
  cat >"${fake_bin}/whiptail" <<'WHIPTAIL'
#!/usr/bin/env bash
case " $* " in
  *' --menu '*)
    printf 'menu\n' >>"$MCSERVER_KIT_TEST_EVENTS"
    if [[ ! -f "$MCSERVER_KIT_TEST_MENU_COUNT" ]]; then
      : >"$MCSERVER_KIT_TEST_MENU_COUNT"
      printf 'update' >&2
    else
      printf 'exit' >&2
    fi ;;
  *' --infobox '*) printf 'loading\n' >>"$MCSERVER_KIT_TEST_EVENTS" ;;
  *' --textbox '*) printf 'result\n' >>"$MCSERVER_KIT_TEST_EVENTS" ;;
esac
WHIPTAIL
  cat >"${fake_bin}/clear" <<'CLEAR'
#!/usr/bin/env bash
printf 'clear\n' >>"$MCSERVER_KIT_TEST_EVENTS"
CLEAR
  cat >"${fake_bin}/curl" <<'CURL'
#!/usr/bin/env bash
printf '%s' "$MCSERVER_KIT_TEST_LATEST_URL"
CURL
  chmod +x "${fake_bin}/whiptail" "${fake_bin}/clear" "${fake_bin}/curl"

  output="$(PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en \
    MCSERVER_KIT_CONFIG="$config_file" MCSERVER_KIT_TUI_TEST=true \
    MCSERVER_KIT_CURRENT_VERSION="$repo_version" \
    MCSERVER_KIT_TEST_LATEST_URL="https://github.com/cotore-game/mcserver-compose-kit/releases/tag/v${repo_version}" \
    MCSERVER_KIT_UPDATE_CACHE_DIR="${temp_dir}/home-transition/cache" \
    MCSERVER_KIT_TEST_EVENTS="$event_log" MCSERVER_KIT_TEST_MENU_COUNT="$menu_count" \
    bash "${REPO_ROOT}/mcserver-kit" home)"
  assert_equal 'absent' "$(grep -Fq 'loading' "$event_log" && printf present || printf absent)" 'progress no longer repeatedly opens whiptail infobox'
  assert_equal 'present' "$(grep -Fq 'result' "$event_log" && printf present)" 'update result is shown in a persistent dialog'
  assert_equal 'menu' "$(tail -n 1 "$event_log")" 'the home menu returns after viewing the update result'
}

test_setup_command() {
  local temp_dir="$1"
  local config_file="${temp_dir}/setup/config.yml"
  local template_dir="${temp_dir}/setup/templates"
  local setup_log="${temp_dir}/setup/setup.log"

  mkdir -p "$(dirname -- "$setup_log")"
  printf '%s\n' \
    'TestOwner' \
    'y' \
    'y' \
    'PlayerTwo' \
    '' \
    'y' \
    '' \
    'y' \
    'playit-secret-for-test' \
    '' \
    '' \
    'y' \
    'y' \
    '' |
    MCSERVER_KIT_CONFIG="$config_file" \
      MCSERVER_KIT_MCID_TEMPLATE_DIR="$template_dir" \
      bash "${REPO_ROOT}/mcserver-kit" setup >"$setup_log" 2>&1

  assert_equal 'present' "$(grep -q 'minecraft_id: "TestOwner"' "$config_file" && printf present)" 'setup writes the Owner MCID'
  assert_equal 'present' "$(grep -q 'completed: true' "$config_file" && printf present)" 'setup marks the initial configuration complete'
  assert_equal 'present' "$(grep -q 'secret_key: "playit-secret-for-test"' "$config_file" && printf present)" 'setup writes the Playit secret'
  assert_equal 'present' "$(grep -q '^PlayerTwo$' "${template_dir}/default.txt" && printf present)" 'setup creates the default whitelist template'
  assert_equal '600' "$(stat -c '%a' "$config_file")" 'setup restricts config.yml permissions'
  assert_equal 'absent' "$(! grep -q 'playit-secret-for-test' "$setup_log" && printf absent)" 'setup does not print the Playit secret'
  assert_equal 'absent' "$(! grep -q 'EULAHave' "$setup_log" && printf absent)" 'setup separates the EULA URL from its prompt'
  assert_equal 'absent' "$(! grep -q 'finish.MCID' "$setup_log" && printf absent)" 'setup separates MCID instructions from the prompt'
  assert_equal '10' "$(tail -c 1 "$setup_log" | od -An -tu1 | tr -d ' ')" 'setup output ends with a newline'
}

test_reset_command() {
  local temp_dir="$1"
  local config_dir="${temp_dir}/reset/config"
  local config_file="${config_dir}/config.yml"
  local template_dir="${config_dir}/mcid-templates"
  local language_file="${config_dir}/language"
  local server_dir="${temp_dir}/reset/servers/keep-me"

  mkdir -p "$template_dir" "$server_dir"
  : >"$config_file"
  printf 'ja\n' >"$language_file"
  : >"${template_dir}/default.txt"
  : >"${server_dir}/level.dat"

    MCSERVER_KIT_CONFIG="$config_file" \
    MCSERVER_KIT_MCID_TEMPLATE_DIR="$template_dir" \
    MCSERVER_KIT_LANGUAGE_FILE="$language_file" \
    bash "${REPO_ROOT}/mcserver-kit" --lang en reset --yes >/dev/null

  assert_equal 'absent' "$([[ ! -f "$config_file" ]] && printf absent)" 'reset removes config.yml'
  assert_equal 'absent' "$([[ ! -d "$template_dir" ]] && printf absent)" 'reset removes MCID templates'
  assert_equal 'absent' "$([[ ! -f "$language_file" ]] && printf absent)" 'reset removes the persistent language preference'
  assert_equal 'present' "$([[ -f "${server_dir}/level.dat" ]] && printf present)" 'reset preserves created servers and worlds'
}

test_config_value_editor() {
  local temp_dir="$1"
  local config_file="${temp_dir}/config-editor/config.yml"
  mkdir -p "$(dirname -- "$config_file")"
  cat >"$config_file" <<'CONFIG'
owner:
  minecraft_id: "BeforeOwner"
access:
  whitelist_template: "default"
CONFIG
  chmod 600 "$config_file"

  assert_equal 'BeforeOwner' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/config-value.py" get "$config_file" owner minecraft_id)" 'config editor reads scalar values'
  python3 "${REPO_ROOT}/libexec/mcserver-kit/config-value.py" set "$config_file" owner minecraft_id 'AfterOwner'
  assert_equal 'AfterOwner' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/config-value.py" get "$config_file" owner minecraft_id)" 'config editor updates scalar values'
  assert_equal 'default' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/config-value.py" get "$config_file" access whitelist_template)" 'config editor preserves unrelated settings'
  assert_equal '600' "$(stat -c '%a' "$config_file")" 'config editor preserves restricted permissions'
}

test_compose_state_parser() {
  local parser="${REPO_ROOT}/libexec/mcserver-kit/compose-state.py"
  assert_equal 'absent' "$(printf '\n' | python3 "$parser")" 'empty Compose output means no containers'
  assert_equal 'absent' "$(printf '[]\n' | python3 "$parser")" 'an empty Compose array means no containers'
  assert_equal 'running' "$(printf '[{"Service":"minecraft","State":"running"}]\n' | python3 "$parser")" 'array output detects the running server'
  assert_equal 'stopped' "$(printf '{"Service":"minecraft","State":"exited"}\n' | python3 "$parser")" 'object output detects a retained container'
  assert_equal 'running' "$(printf '%s\n%s\n' '{"Service":"playit","State":"running"}' '{"Service":"minecraft","State":"running"}' | python3 "$parser")" 'newline-delimited output finds the Minecraft container'
  assert_equal 'unavailable' "$(printf '{invalid\n' | python3 "$parser")" 'malformed Compose JSON is not mistaken for no container'
  assert_equal 'unavailable' "$(printf '123\n' | python3 "$parser")" 'unexpected Compose JSON shapes are rejected'
}

test_server_management() {
  local temp_dir="$1"
  local root="${temp_dir}/server-management/servers"
  local config_file="${temp_dir}/server-management/config.yml"
  local fake_bin="${temp_dir}/server-management/bin"
  local docker_log="${temp_dir}/server-management/docker.log"
  local output

  mkdir -p "${root}/alpha/data" "$fake_bin"
  : >"${root}/alpha/compose.yaml"
  cat >"$config_file" <<CONFIG
paths:
  server_root: "$root"
CONFIG
  cat >"${fake_bin}/docker" <<'DOCKER'
#!/usr/bin/env bash
printf '%s|%s\n' "$PWD" "$*" >>"$MCSERVER_KIT_TEST_DOCKER_LOG"
case "$*" in
  'compose ps -a --format json')
    case "${MCSERVER_KIT_TEST_DOCKER_STATE:-running}" in
      running) printf '{"Service":"minecraft","State":"running"}\n' ;;
      exited) printf '[{"Service":"minecraft","State":"exited"}]\n' ;;
      absent) : ;;
      unavailable) exit 1 ;;
    esac ;;
  'compose ps -a') printf 'NAME  SERVICE  STATUS\n' ;;
esac
DOCKER
  chmod +x "${fake_bin}/docker"

  output="$(PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    MCSERVER_KIT_TEST_DOCKER_LOG="$docker_log" bash "${REPO_ROOT}/mcserver-kit" list)"
  assert_equal 'present' "$(grep -q 'alpha.*running' <<<"$output" && printf present)" 'list shows managed servers and their status'

  output="$(PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    MCSERVER_KIT_TEST_DOCKER_STATE=exited MCSERVER_KIT_TEST_DOCKER_LOG="$docker_log" \
    bash "${REPO_ROOT}/mcserver-kit" list)"
  assert_equal 'present' "$(grep -q 'alpha.*stopped (container retained)' <<<"$output" && printf present)" \
    'list distinguishes stopped containers from removed containers'
  output="$(PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    MCSERVER_KIT_TEST_DOCKER_STATE=absent MCSERVER_KIT_TEST_DOCKER_LOG="$docker_log" \
    bash "${REPO_ROOT}/mcserver-kit" server alpha status)"
  assert_equal 'present' "$(grep -q 'No containers exist' <<<"$output" && printf present)" \
    'status explains an empty container list'
  output="$(PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    MCSERVER_KIT_TEST_DOCKER_STATE=absent MCSERVER_KIT_TEST_DOCKER_LOG="$docker_log" \
    bash "${REPO_ROOT}/mcserver-kit" server alpha logs --no-follow)"
  assert_equal 'present' "$(grep -q 'there are no container logs' <<<"$output" && printf present)" \
    'logs explain when no container exists'
  output="$(PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    MCSERVER_KIT_TEST_DOCKER_STATE=unavailable MCSERVER_KIT_TEST_DOCKER_LOG="$docker_log" \
    bash "${REPO_ROOT}/mcserver-kit" list)"
  assert_equal 'present' "$(grep -q 'Docker unavailable' <<<"$output" && printf present)" \
    'Docker failures are not mislabeled as stopped servers'

  PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    MCSERVER_KIT_TEST_DOCKER_LOG="$docker_log" bash "${REPO_ROOT}/mcserver-kit" server alpha start >/dev/null
  assert_equal 'present' "$(grep -qF "${root}/alpha|compose config --quiet" "$docker_log" && printf present)" 'start validates compose in the selected server directory'
  assert_equal 'present' "$(grep -qF "${root}/alpha|compose up -d" "$docker_log" && printf present)" 'start launches the selected server'

  PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    MCSERVER_KIT_TEST_DOCKER_LOG="$docker_log" bash "${REPO_ROOT}/mcserver-kit" server alpha shutdown >/dev/null
  assert_equal 'present' "$(grep -qF "${root}/alpha|compose stop" "$docker_log" && printf present)" 'shutdown stops the selected server without deleting its data'

  assert_fails 'server IDs cannot traverse outside the configured root' \
    env PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
      MCSERVER_KIT_TEST_DOCKER_LOG="$docker_log" bash "${REPO_ROOT}/mcserver-kit" server ../alpha status
}

test_properties_source_migration_and_cli() {
  local temp_dir="$1"
  local root="${temp_dir}/properties-source/servers"
  local server_dir="${root}/alpha"
  local config_file="${temp_dir}/properties-source/config.yml"
  local fake_bin="${temp_dir}/properties-source/bin"
  local import_dir="${temp_dir}/properties-source/import"
  local properties="${server_dir}/data/server.properties"
  local output backup_id

  mkdir -p "$fake_bin" "$import_dir" "${server_dir}/data/world"
  cat >"$config_file" <<CONFIG
paths:
  server_root: "$root"
CONFIG
  cat >"${server_dir}/.env" <<'ENV'
MC_VERSION="26.3"
MC_MEMORY="8G"
ENV
  cat >"${server_dir}/server.env" <<'ENV'
MOTD="Environment MOTD"
DIFFICULTY="hard"
WHITELIST="Alice"
EXISTING_WHITELIST_FILE="SYNC_FILE_MERGE_LIST"
OPS="Admin"
EXISTING_OPS_FILE="SYNC_FILE_MERGE_LIST"
CUSTOM_SERVER_PROPERTIES="plugin.option=enabled"
OVERRIDE_SERVER_PROPERTIES="true"
ENV
  cat >"${server_dir}/compose.yaml" <<'COMPOSE'
services:
  minecraft:
    image: itzg/minecraft-server:latest
    env_file:
      - server.env
    environment:
      EULA: "TRUE"
      VERSION: "${MC_VERSION}"
      MEMORY: "${MC_MEMORY}"
      LEVEL: "world"
      PVP: "false"
    volumes:
      - ./data:/data
COMPOSE
  cat >"$properties" <<'PROPERTIES'
# Keep this operator comment
motd=Old MOTD
difficulty=easy
pvp=true
level-name=world
server-port=25565
enable-rcon=true
rcon.password=test-only-secret
PROPERTIES
  cat >"${fake_bin}/docker" <<'DOCKER'
#!/usr/bin/env bash
if [[ "$*" == 'compose ps --status running --services' && "${MCSERVER_KIT_TEST_RUNNING:-false}" == true ]]; then
  printf 'minecraft\n'
fi
exit 0
DOCKER
  chmod +x "${fake_bin}/docker"

  output="$(PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    bash "${REPO_ROOT}/mcserver-kit" server alpha properties migrate)"
  assert_equal 'present' "$(grep -q 'is now the source of truth' <<<"$output" && printf present)" 'migration reports the source-of-truth switch'
  assert_equal 'properties' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" source-mode "$server_dir")" 'migration marks server.properties as authoritative'
  assert_equal 'Environment MOTD' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-key-get "$properties" motd)" 'migration applies the effective environment MOTD'
  assert_equal 'hard' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-key-get "$properties" difficulty)" 'migration applies managed environment properties'
  assert_equal 'absent' "$(! grep -q '^pvp=' "$properties" && printf absent)" 'migration removes the obsolete pvp property'
  assert_equal 'present' "$(grep -q 'gamerule minecraft:pvp false' "${server_dir}/server.env" && printf present)" 'migration routes PVP through the Minecraft 26.3 game rule'
  assert_equal 'false' "$(PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" bash "${REPO_ROOT}/mcserver-kit" server alpha properties get pvp)" 'the CLI reads the game rule value'
  PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    bash "${REPO_ROOT}/mcserver-kit" server alpha properties set pvp true >/dev/null
  assert_equal 'true' "$(PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    bash "${REPO_ROOT}/mcserver-kit" server alpha properties get pvp)" 'the CLI updates the game rule value'
  assert_equal 'absent' "$(! grep -q '^pvp=' "$properties" && printf absent)" 'editing PVP does not recreate the obsolete property'
  PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    bash "${REPO_ROOT}/mcserver-kit" server alpha properties set pvp false >/dev/null
  assert_equal 'enabled' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-key-get "$properties" plugin.option)" 'migration preserves custom properties'
  assert_equal 'present' "$(grep -q '^# Keep this operator comment$' "$properties" && printf present)" 'migration preserves existing comments'
  assert_equal 'absent' "$(! grep -q '^MOTD=' "${server_dir}/server.env" && printf absent)" 'migration removes duplicated property variables from server.env'
  assert_equal 'Alice' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" get "${server_dir}/server.env" WHITELIST)" 'migration retains non-property whitelist membership management'
  assert_equal 'absent' "$(! grep -q '^      PVP:' "${server_dir}/compose.yaml" && printf absent)" 'migration removes direct Compose property overrides'
  assert_equal 'present' "$(find "${server_dir}/backups/source-migrations" -name server.env -type f -print -quit | grep -q . && printf present)" 'migration backs up the previous server.env'
  assert_equal 'present' "$(find "${server_dir}/backups/source-migrations" -name server.properties -type f -print -quit | grep -q . && printf present)" 'migration backs up the previous server.properties'
  output="$(PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    bash "${REPO_ROOT}/mcserver-kit" server alpha properties migrate)"
  assert_equal 'present' "$(grep -q 'already the source of truth' <<<"$output" && printf present)" 'repeated migration is a no-op'
  assert_equal '1' "$(find "${server_dir}/backups/source-migrations" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')" 'repeated migration does not create another backup'
  cat >"${fake_bin}/whiptail" <<'WHIPTAIL'
#!/usr/bin/env bash
case " $* " in
  *' --menu '*) printf '__exit' >&2 ;;
  *' --yesno '*) exit 1 ;;
esac
WHIPTAIL
  chmod +x "${fake_bin}/whiptail"
  PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en \
    bash "${REPO_ROOT}/libexec/mcserver-kit/server-properties-tui.sh" alpha "$server_dir"
  assert_equal 'absent' "$(! grep -q '^MOTD=' "${server_dir}/server.env" && printf absent)" 'opening the TUI does not recreate property variables after migration'

  output="$(PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    bash "${REPO_ROOT}/mcserver-kit" server alpha properties list)"
  assert_equal 'present' "$(grep -q '^plugin.option=enabled$' <<<"$output" && printf present)" 'the CLI lists arbitrary properties'
  assert_equal 'Environment MOTD' "$(PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    bash "${REPO_ROOT}/mcserver-kit" server alpha properties get motd)" 'the CLI reads a property by its Minecraft key'
  assert_fails 'the CLI rejects a level-name outside the managed data/world layout' \
    env PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
      bash "${REPO_ROOT}/mcserver-kit" server alpha properties set level-name OtherWorld
  assert_equal 'world' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-key-get "$properties" level-name)" 'a rejected world path does not alter server.properties'

  assert_fails 'property mutation is refused while the server is running' \
    env PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
      MCSERVER_KIT_TEST_RUNNING=true bash "${REPO_ROOT}/mcserver-kit" server alpha properties set motd unsafe
  assert_equal 'Environment MOTD' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-key-get "$properties" motd)" 'a refused running-server edit leaves properties unchanged'

  PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    bash "${REPO_ROOT}/mcserver-kit" server alpha properties backup >/dev/null
  backup_id="$(PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    bash "${REPO_ROOT}/mcserver-kit" server alpha properties backups | head -n 1)"
  PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    bash "${REPO_ROOT}/mcserver-kit" server alpha properties set motd 'Changed MOTD' >/dev/null
  assert_equal 'Changed MOTD' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-key-get "$properties" motd)" 'the CLI edits the authoritative file directly'
  PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    bash "${REPO_ROOT}/mcserver-kit" server alpha properties add mod.custom 'custom value' >/dev/null
  assert_equal 'custom value' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-key-get "$properties" mod.custom)" 'the CLI adds unknown mod properties'
  PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    bash "${REPO_ROOT}/mcserver-kit" server alpha properties remove mod.custom >/dev/null
  assert_equal 'absent' "$(! grep -q '^mod.custom=' "$properties" && printf absent)" 'the CLI removes arbitrary properties'
  cat >"${import_dir}/server.properties" <<'PROPERTIES'
motd=Imported MOTD
level-name=DistributedWorld
server-port=25565
plugin.imported=true
PROPERTIES
  output="$(PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    bash "${REPO_ROOT}/mcserver-kit" server alpha properties import "${import_dir}/server.properties")"
  assert_equal 'present' "$(grep -q 'is the source of truth' <<<"$output" && printf present)" 'direct import reports the authoritative properties file'
  assert_equal 'Imported MOTD' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-key-get "$properties" motd)" 'direct import replaces properties content'
  assert_equal 'world' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-key-get "$properties" level-name)" 'direct import retains the managed data/world layout'
  PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    bash "${REPO_ROOT}/mcserver-kit" server alpha properties restore "$backup_id" >/dev/null
  assert_equal 'Environment MOTD' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-key-get "$properties" motd)" 'restore replaces the file with the selected snapshot'
  assert_equal 'present' "$(find "${server_dir}/backups/server-properties" -name '*-before-restore.properties' -print -quit | grep -q . && printf present)" 'restore first backs up the file it replaces'
}

test_server_deletion() {
  local temp_dir="$1"
  local root="${temp_dir}/server-deletion/servers"
  local outside="${temp_dir}/server-deletion/outside"
  local config_file="${temp_dir}/server-deletion/config.yml"
  local fake_bin="${temp_dir}/server-deletion/bin"
  local docker_log="${temp_dir}/server-deletion/docker.log"
  local id output

  mkdir -p "$fake_bin" "$outside/data"
  : >"${outside}/compose.yaml"
  : >"${outside}/data/must-survive"
  for id in cancelled mismatch down-failure deleted; do
    mkdir -p "${root}/${id}/data"
    : >"${root}/${id}/compose.yaml"
    : >"${root}/${id}/data/world-data"
    : >"${root}/${id}/server.env"
  done
  ln -s "$outside" "${root}/linked"
  cat >"$config_file" <<CONFIG
paths:
  server_root: "$root"
CONFIG
  cat >"${fake_bin}/docker" <<'DOCKER'
#!/usr/bin/env bash
printf '%s|%s\n' "$PWD" "$*" >>"$MCSERVER_KIT_TEST_DOCKER_LOG"
if [[ "$*" == 'compose down' && "${MCSERVER_KIT_TEST_DOWN_FAILURE:-false}" == true ]]; then
  printf 'simulated compose down failure\n' >&2
  exit 42
fi
DOCKER
  chmod +x "${fake_bin}/docker"

  output="$(printf 'n\n' | PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en \
    MCSERVER_KIT_CONFIG="$config_file" MCSERVER_KIT_TEST_DOCKER_LOG="$docker_log" \
    bash "${REPO_ROOT}/mcserver-kit" server cancelled delete 2>&1)"
  assert_equal 'present' "$([[ -d "${root}/cancelled" ]] && printf present)" 'first deletion confirmation can cancel without changing the server'
  assert_equal 'present' "$(grep -Fq "Target: ${root}/cancelled" <<<"$output" && printf present)" 'deletion shows the exact absolute target path'

  output="$(printf 'y\nwrong-id\n' | PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en \
    MCSERVER_KIT_CONFIG="$config_file" MCSERVER_KIT_TEST_DOCKER_LOG="$docker_log" \
    bash "${REPO_ROOT}/mcserver-kit" server mismatch delete 2>&1)"
  assert_equal 'present' "$([[ -d "${root}/mismatch" ]] && printf present)" 'a mismatched server ID preserves the server'
  assert_equal 'present' "$(grep -q 'Nothing was deleted' <<<"$output" && printf present)" 'an ID mismatch reports that nothing was deleted'

  assert_fails 'a symbolic-link server target is rejected before confirmation' \
    env PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
      MCSERVER_KIT_TEST_DOCKER_LOG="$docker_log" bash "${REPO_ROOT}/mcserver-kit" server linked delete
  assert_equal 'present' "$([[ -f "${outside}/data/must-survive" ]] && printf present)" 'rejecting a symbolic link preserves its external target'

  tests_run=$((tests_run + 1))
  if printf 'y\ndown-failure\n' | PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en \
    MCSERVER_KIT_CONFIG="$config_file" MCSERVER_KIT_TEST_DOCKER_LOG="$docker_log" \
    MCSERVER_KIT_TEST_DOWN_FAILURE=true \
    bash "${REPO_ROOT}/mcserver-kit" server down-failure delete >/dev/null 2>&1; then
    printf 'FAIL: a compose down failure should abort permanent deletion\n' >&2
    return 1
  fi
  assert_equal 'present' "$([[ -f "${root}/down-failure/data/world-data" ]] && printf present)" 'a compose down failure preserves the complete server folder'

  output="$(printf 'y\ndeleted\n' | PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en \
    MCSERVER_KIT_CONFIG="$config_file" MCSERVER_KIT_TEST_DOCKER_LOG="$docker_log" \
    bash "${REPO_ROOT}/mcserver-kit" server deleted delete 2>&1)"
  assert_equal 'absent' "$([[ ! -e "${root}/deleted" ]] && printf absent)" 'two matching confirmations permanently delete the server folder'
  assert_equal 'present' "$(grep -Fq "${root}/deleted|compose down" "$docker_log" && printf present)" 'containers are brought down before deleting the server folder'
  assert_equal 'present' "$(grep -q 'Permanently deleted server deleted' <<<"$output" && printf present)" 'successful deletion reports the deleted server ID'
}

test_home_server_deletion() {
  local temp_dir="$1"
  local root="${temp_dir}/home-delete/servers"
  local server_dir="${root}/alpha"
  local config_file="${temp_dir}/home-delete/config.yml"
  local fake_bin="${temp_dir}/home-delete/bin"
  local menu_count="${temp_dir}/home-delete/menu-count"
  local docker_log="${temp_dir}/home-delete/docker.log"
  local dialog_log="${temp_dir}/home-delete/dialog.log"

  mkdir -p "$fake_bin" "${server_dir}/data"
  : >"${server_dir}/compose.yaml"
  : >"${server_dir}/data/world-data"
  cat >"$config_file" <<CONFIG
paths:
  server_root: "$root"
CONFIG
  cat >"${fake_bin}/docker" <<'DOCKER'
#!/usr/bin/env bash
printf '%s|%s\n' "$PWD" "$*" >>"$MCSERVER_KIT_TEST_DOCKER_LOG"
if [[ "$*" == 'compose ps -a --format json' ]]; then
  printf '[]\n'
fi
DOCKER
  cat >"${fake_bin}/whiptail" <<'WHIPTAIL'
#!/usr/bin/env bash
case " $* " in
  *' --menu '*)
    count=0
    [[ ! -f "$MCSERVER_KIT_TEST_MENU_COUNT" ]] || count="$(<"$MCSERVER_KIT_TEST_MENU_COUNT")"
    count=$((count + 1))
    printf '%s\n' "$count" >"$MCSERVER_KIT_TEST_MENU_COUNT"
    case "$count" in
      1) printf 'servers' >&2 ;;
      2) printf 'alpha' >&2 ;;
      3) printf 'delete' >&2 ;;
      4) printf '__back' >&2 ;;
      *) printf 'exit' >&2 ;;
    esac
    ;;
  *' --yesno '*)
    printf 'first-confirmation|%s\n' "$*" >>"$MCSERVER_KIT_TEST_DIALOG_LOG"
    exit 0
    ;;
  *' --inputbox '*)
    printf 'second-confirmation|%s\n' "$*" >>"$MCSERVER_KIT_TEST_DIALOG_LOG"
    printf 'alpha' >&2
    ;;
  *' --textbox '*)
    while (($#)); do
      if [[ "$1" == --textbox ]]; then
        shift
        printf 'result|%s\n' "$(<"$1")" >>"$MCSERVER_KIT_TEST_DIALOG_LOG"
        break
      fi
      shift
    done
    ;;
esac
WHIPTAIL
  chmod +x "${fake_bin}/docker" "${fake_bin}/whiptail"

  PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    MCSERVER_KIT_TUI_TEST=true MCSERVER_KIT_TEST_MENU_COUNT="$menu_count" \
    MCSERVER_KIT_TEST_DOCKER_LOG="$docker_log" MCSERVER_KIT_TEST_DIALOG_LOG="$dialog_log" \
    bash "${REPO_ROOT}/mcserver-kit" home

  assert_equal 'absent' "$([[ ! -e "$server_dir" ]] && printf absent)" 'the TUI permanently deletes a server after both confirmations'
  assert_equal 'present' "$(grep -Fq "Target: ${server_dir}" "$dialog_log" && printf present)" 'the TUI first confirmation shows the absolute deletion target'
  assert_equal 'present' "$(grep -Fq "Type the server ID 'alpha'" "$dialog_log" && printf present)" 'the TUI requires the exact server ID as its second confirmation'
  assert_equal 'present' "$(grep -Fq "${server_dir}|compose down" "$docker_log" && printf present)" 'the TUI brings containers down before deleting the server folder'
}
test_server_property_editor() {
  local temp_dir="$1"
  local server_dir="${temp_dir}/property-editor/alpha"
  local properties="${server_dir}/data/server.properties"
  local server_env="${server_dir}/server.env"
  local config_file="${temp_dir}/property-editor/config.yml"
  local fake_bin="${temp_dir}/property-editor/bin"
  local whiptail_state="${temp_dir}/property-editor/whiptail-state"
  mkdir -p "$(dirname -- "$properties")"
  cat >"${server_dir}/.env" <<'ENV'
MC_MOTD="Existing MOTD"
MC_WHITELIST="Alice,Bob"
ENV
  cat >"${server_dir}/compose.yaml" <<'COMPOSE'
services:
  minecraft:
    image: itzg/minecraft-server:java21
    environment:
      EULA: "TRUE"
      DIFFICULTY: "normal"
      MAX_PLAYERS: "12"
      MOTD: "${MC_MOTD}"
      ALLOW_FLIGHT: "TRUE"
      ENABLE_RCON: "true"
      RCON_PASSWORD: "legacy-secret"
    volumes:
      - ./data:/data
COMPOSE
  cat >"$properties" <<'PROPERTIES'
#Minecraft server properties
difficulty=easy
pvp=true
view-distance=10
PROPERTIES

  python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" migrate-to-properties "$server_dir" >/dev/null
  assert_equal 'present' "$(find "${server_dir}/backups/source-migrations" -name compose.yaml -type f -print -quit | grep -q . && printf present)" 'migration backs up the original Compose file'
  assert_equal 'present' "$(grep -q '^      DIFFICULTY:' "${server_dir}"/backups/source-migrations/*/compose.yaml && printf present)" 'the migration backup preserves original settings'
  assert_equal 'properties' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" source-mode "$server_dir")" 'migration uses server.properties in one step'
  assert_equal 'Existing MOTD' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-key-get "$properties" motd)" 'migration resolves existing Compose interpolation'
  assert_equal 'normal' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-key-get "$properties" difficulty)" 'migration prefers existing Compose settings'
  assert_equal 'true' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-key-get "$properties" pvp)" 'migration preserves properties not managed by Compose'
  assert_equal 'Alice,Bob' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" get "$server_env" WHITELIST)" 'migration imports the existing whitelist'
  assert_equal 'true' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-key-get "$properties" white-list)" 'migration keeps a configured whitelist enabled'
  assert_equal 'legacy-secret' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-key-get "$properties" rcon.password)" 'migration preserves legacy Compose RCON settings'
  assert_equal 'legacy-secret' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" get "$server_env" RCON_PASSWORD)" 'RCON client settings follow the authoritative file'
  assert_equal 'present' "$(grep -q '^    env_file:$' "${server_dir}/compose.yaml" && printf present)" 'migration adds server.env to Compose'
  assert_equal 'absent' "$(! grep -q '^      DIFFICULTY:' "${server_dir}/compose.yaml" && printf absent)" 'migration removes conflicting Compose property values'
  assert_equal '600' "$(stat -c '%a' "$server_env")" 'unified settings are private'

  python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" migrate-to-properties "$server_dir" >/dev/null
  assert_equal '1' "$(grep -c '^      - server.env$' "${server_dir}/compose.yaml")" 'migration is idempotent'

  python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-key-set "$properties" difficulty hard
  assert_equal 'hard' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-key-get "$properties" difficulty)" 'the settings editor updates the authoritative file'
  assert_equal 'absent' "$(! grep -q '^DIFFICULTY=' "$server_env" && printf absent)" 'the environment has no duplicate difficulty setting'

  mkdir -p "$fake_bin"
  cat >"${fake_bin}/docker" <<'DOCKER'
#!/usr/bin/env bash
exit 0
DOCKER
  cat >"${fake_bin}/whiptail" <<'WHIPTAIL'
#!/usr/bin/env bash
case " $* " in
  *' --inputbox '*) printf 'Unified MOTD' >&2 ;;
  *' --yesno '*) exit 1 ;;
  *' --menu '*)
    count=0
    [[ -f "$MCSERVER_KIT_TEST_WHIPTAIL_STATE" ]] && count="$(cat "$MCSERVER_KIT_TEST_WHIPTAIL_STATE")"
    count=$((count + 1))
    printf '%s\n' "$count" >"$MCSERVER_KIT_TEST_WHIPTAIL_STATE"
    if [[ "$count" -eq 1 ]]; then printf 'MOTD' >&2; else printf '__exit' >&2; fi
    ;;
  *) exit 0 ;;
esac
WHIPTAIL
  chmod +x "${fake_bin}/docker" "${fake_bin}/whiptail"
  cat >"$config_file" <<CONFIG
paths:
  server_root: "$(dirname "$server_dir")"
CONFIG
  PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    MCSERVER_KIT_TEST_WHIPTAIL_STATE="$whiptail_state" \
    bash "${REPO_ROOT}/libexec/mcserver-kit/server-properties-tui.sh" alpha "$server_dir" >/dev/null
  assert_equal 'Unified MOTD' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-key-get "$properties" motd)" 'the properties TUI updates the authoritative file'
}

test_property_import_and_explorer() {
  local temp_dir="$1" root
  root="${temp_dir}/property-import/servers"
  local config_file="${temp_dir}/property-import/config.yml"
  local fake_bin="${temp_dir}/property-import/bin"
  local source_dir="${temp_dir}/property-import/distribution"
  local server_dir="${root}/alpha" output
  mkdir -p "${server_dir}/data" "$fake_bin" "$source_dir"
  cat >"$config_file" <<CONFIG
paths:
  server_root: "$root"
CONFIG
  cat >"${server_dir}/compose.yaml" <<'COMPOSE'
services:
  minecraft:
    image: itzg/minecraft-server:java21
    env_file:
      - server.env
    volumes:
      - ./data:/data
COMPOSE
  cat >"${server_dir}/server.env" <<'ENV'
MOTD="Old MOTD"
DIFFICULTY="easy"
ENV
  cat >"${server_dir}/data/server.properties" <<'PROPERTIES'
# original
motd=Old MOTD
PROPERTIES
  cat >"${source_dir}/server.properties" <<'PROPERTIES'
# distributed settings
motd=Distributed MOTD
difficulty=hard
level-name=Fantasia_Arena_World
level-type=minecraft\:normal
custom-setting=preserve-me
plugin.option=enabled
plugin.label=\u00a7a
plugin.description=first \
  second
PROPERTIES
  cat >"${fake_bin}/docker" <<'DOCKER'
#!/usr/bin/env bash
if [[ "$*" == 'compose ps --status running --services' && "${MCSERVER_KIT_TEST_RUNNING:-false}" == true ]]; then
  printf 'minecraft\n'
fi
if [[ "${MCSERVER_KIT_TEST_DOCKER_MISSING:-false}" == true ]]; then
  printf "The command 'docker' could not be found in this WSL 2 distro.\n" >&2
  exit 127
fi
DOCKER
  cat >"${fake_bin}/wslpath" <<'WSLPATH'
#!/usr/bin/env bash
printf 'WIN:%s\n' "$2"
WSLPATH
  cat >"${fake_bin}/explorer.exe" <<'EXPLORER'
#!/usr/bin/env bash
printf '%s\n' "$1" >"$MCSERVER_KIT_TEST_EXPLORER_LOG"
[[ -z "${MCSERVER_KIT_TEST_EXPLORER_ERROR:-}" ]] || printf '%s\n' "$MCSERVER_KIT_TEST_EXPLORER_ERROR" >&2
exit "${MCSERVER_KIT_TEST_EXPLORER_STATUS:-0}"
EXPLORER
  chmod +x "${fake_bin}/docker" "${fake_bin}/wslpath" "${fake_bin}/explorer.exe"

  : >"${source_dir}/invalid.properties"
  assert_fails 'invalid property input is rejected before migration' \
    env PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
      bash "${REPO_ROOT}/mcserver-kit" server alpha import-properties "${source_dir}/invalid.properties"
  assert_equal 'absent' "$([[ ! -d "${server_dir}/backups/source-migrations" ]] && printf absent)" 'invalid import does not migrate server settings'

  mkdir -p "${source_dir}/incompatible"
  cat >"${source_dir}/incompatible/server.properties" <<'PROPERTIES'
motd=Should not be imported
server-port=25566
PROPERTIES
  assert_fails 'an incompatible server port is rejected before migration' \
    env PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
      bash "${REPO_ROOT}/mcserver-kit" server alpha import-properties "${source_dir}/incompatible/server.properties"
  assert_equal 'Old MOTD' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" get "${server_dir}/server.env" MOTD)" 'rejected import leaves the environment unchanged'

  cat >"${source_dir}/incompatible/server.properties" <<'PROPERTIES'
plugin.option=\u12G4
PROPERTIES
  assert_fails 'malformed Unicode escapes are rejected before migration' \
    env PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
      bash "${REPO_ROOT}/mcserver-kit" server alpha import-properties "${source_dir}/incompatible/server.properties"
  assert_equal 'Old MOTD' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" get "${server_dir}/server.env" MOTD)" 'malformed escape leaves the environment unchanged'

  assert_fails 'import refuses to replace properties while the server is running' \
    env PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
      MCSERVER_KIT_TEST_RUNNING=true bash "${REPO_ROOT}/mcserver-kit" server alpha import-properties "${source_dir}/server.properties"
  assert_equal 'Old MOTD' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-get "${server_dir}/data/server.properties" MOTD)" 'running server keeps the original properties'

  output="$(PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    bash "${REPO_ROOT}/mcserver-kit" server alpha import-properties "${source_dir}/server.properties")"
  assert_equal 'Distributed MOTD' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-get "${server_dir}/data/server.properties" MOTD)" 'import copies the supplied server.properties'
  assert_equal 'properties' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" source-mode "$server_dir")" 'import migrates directly to server.properties authority'
  assert_equal 'absent' "$(! grep -q '^MOTD=' "${server_dir}/server.env" && printf absent)" 'import does not copy properties into server.env'
  assert_equal 'hard' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-key-get "${server_dir}/data/server.properties" difficulty)" 'import updates difficulty in the authoritative file'
  assert_equal 'minecraft:normal' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-key-get "${server_dir}/data/server.properties" level-type)" 'import decodes Java escapes'
  assert_equal 'first second' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-key-get "${server_dir}/data/server.properties" plugin.description)" 'import preserves continued property values'
  assert_equal 'world' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-key-get "${server_dir}/data/server.properties" level-name)" 'source world name does not override the managed world directory'
  assert_equal 'present' "$(grep -q 'custom-setting=preserve-me' "${server_dir}/data/server.properties" && printf present)" 'import keeps custom settings'
  assert_equal 'present' "$(grep -q 'motd=Old MOTD' "${server_dir}"/backups/server-properties/*-before-import.properties && printf present)" 'import backs up the previous properties'
  assert_equal 'present' "$(grep -q 'Previous server.properties backup' <<<"$output" && printf present)" 'import reports the backup location'

  assert_equal 'present' "$(find "${server_dir}/backups/source-migrations" -name server.env -type f -print -quit | grep -q . && printf present)" 'import migration backs up server.env'

  cat >"${fake_bin}/whiptail" <<'WHIPTAIL'
#!/usr/bin/env bash
case " $* " in
  *' --inputbox '*) printf 'TUI MOTD' >&2 ;;
  *' --yesno '*) exit 1 ;;
  *' --menu '*)
    if [[ -f "$MCSERVER_KIT_TEST_WHIPTAIL_STATE" ]]; then
      printf '__exit' >&2
    else
      : >"$MCSERVER_KIT_TEST_WHIPTAIL_STATE"
      printf 'MOTD' >&2
    fi
    ;;
  *) exit 0 ;;
esac
WHIPTAIL
  chmod +x "${fake_bin}/whiptail"
  PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    MCSERVER_KIT_TEST_WHIPTAIL_STATE="${temp_dir}/property-import/whiptail-state" \
    bash "${REPO_ROOT}/libexec/mcserver-kit/server-properties-tui.sh" alpha "$server_dir" >/dev/null
  assert_equal 'TUI MOTD' "$(python3 "${REPO_ROOT}/libexec/mcserver-kit/server-config.py" property-get "${server_dir}/data/server.properties" MOTD)" 'the TUI edits the authoritative data file'
  assert_equal 'absent' "$(! grep -q '^MOTD=' "${server_dir}/server.env" && printf absent)" 'TUI editing does not recreate environment property overrides'

  PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
    MCSERVER_KIT_TEST_EXPLORER_LOG="${temp_dir}/property-import/explorer.log" \
    bash "${REPO_ROOT}/mcserver-kit" server alpha open data
  assert_equal "WIN:${server_dir}/data" "$(<"${temp_dir}/property-import/explorer.log")" 'open data passes the persistent folder to Explorer'

  for part in data server; do
    output="$(PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en MCSERVER_KIT_CONFIG="$config_file" \
      MCSERVER_KIT_TEST_EXPLORER_LOG="${temp_dir}/property-import/explorer.log" \
      MCSERVER_KIT_TEST_EXPLORER_STATUS=1 \
      bash "${REPO_ROOT}/mcserver-kit" server alpha open "$part")"
    assert_equal '' "$output" "Explorer silent status 1 succeeds for $part without an error dialog"
  done
  assert_fails 'Explorer failure with diagnostics remains an error' \
    env PATH="${fake_bin}:$PATH" MCSERVER_KIT_CONFIG="$config_file" \
      MCSERVER_KIT_TEST_EXPLORER_LOG="${temp_dir}/property-import/explorer.log" \
      MCSERVER_KIT_TEST_EXPLORER_STATUS=1 MCSERVER_KIT_TEST_EXPLORER_ERROR='Access denied' \
      bash "${REPO_ROOT}/mcserver-kit" server alpha open data
  assert_fails 'Explorer execution failure remains an error' \
    env PATH="${fake_bin}:$PATH" MCSERVER_KIT_CONFIG="$config_file" \
      MCSERVER_KIT_TEST_EXPLORER_LOG="${temp_dir}/property-import/explorer.log" \
      MCSERVER_KIT_TEST_EXPLORER_STATUS=126 \
      bash "${REPO_ROOT}/mcserver-kit" server alpha open server

  cat >"${fake_bin}/whiptail" <<'WHIPTAIL'
#!/usr/bin/env bash
while (($#)); do
  case "$1" in
    --textbox) cat "$2" >"$MCSERVER_KIT_TEST_DIALOG_LOG"; exit 0 ;;
    --menu) printf '__exit' >&2; exit 0 ;;
  esac
  shift
done
WHIPTAIL
  local result=0
  output="$(PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en \
    MCSERVER_KIT_TEST_DOCKER_MISSING=true \
    MCSERVER_KIT_TEST_DIALOG_LOG="${temp_dir}/property-import/dialog.log" \
    bash "${REPO_ROOT}/libexec/mcserver-kit/server-properties-tui.sh" alpha "$server_dir" 2>&1)" || result=$?
  assert_equal 127 "$result" 'properties preserves the Docker failure exit code'
  assert_equal '' "$output" 'Docker errors do not flash on the underlying terminal'
  assert_equal "The command 'docker' could not be found in this WSL 2 distro." "$(<"${temp_dir}/property-import/dialog.log")" 'Docker diagnostic is presented in a persistent TUI textbox'
  PATH="${fake_bin}:$PATH" MCSERVER_KIT_LANG=en \
    bash "${REPO_ROOT}/libexec/mcserver-kit/server-properties-tui.sh" alpha "$server_dir"
  assert_equal 0 "$?" 'closing properties without changes succeeds'
}

main() {
  PYTHONDONTWRITEBYTECODE=1 python3 "${REPO_ROOT}/tests/test-tui-progress.py"
  PYTHONDONTWRITEBYTECODE=1 python3 "${REPO_ROOT}/tests/test-tui-session.py"
  TEST_TEMP_DIR="$(mktemp -d)"
  trap cleanup EXIT

  python3 "${REPO_ROOT}/tests/test-properties-initialization.py"
  python3 "${REPO_ROOT}/tests/test-versioned-settings.py"
  python3 "${REPO_ROOT}/tests/test-properties-tui.py"

  test_version_resolution
  test_locales
  test_locale_fallback
  test_server_raw_listing "$TEST_TEMP_DIR"
  test_installer_version_selection
  test_update_check "$TEST_TEMP_DIR"
  test_setup_gate "$TEST_TEMP_DIR"
  test_input_normalization
  test_world_discovery "$TEST_TEMP_DIR"
  test_saved_version_detection "$TEST_TEMP_DIR"
  test_read_only_world_import "$TEST_TEMP_DIR"
  test_nested_zip_import "$TEST_TEMP_DIR"
  test_create_start_failure "$TEST_TEMP_DIR"
  test_creation_flow "$TEST_TEMP_DIR"
  test_local_installation "$TEST_TEMP_DIR"
  test_setup_command "$TEST_TEMP_DIR"
  test_reset_command "$TEST_TEMP_DIR"
  test_config_value_editor "$TEST_TEMP_DIR"
  test_compose_state_parser
  test_server_management "$TEST_TEMP_DIR"
  test_properties_source_migration_and_cli "$TEST_TEMP_DIR"
  test_server_deletion "$TEST_TEMP_DIR"
  test_home_server_deletion "$TEST_TEMP_DIR"
  test_server_property_editor "$TEST_TEMP_DIR"
  test_property_import_and_explorer "$TEST_TEMP_DIR"
  test_home_dashboard "$TEST_TEMP_DIR"
  test_home_background_update "$TEST_TEMP_DIR"
  test_home_screen_transition_after_current_update "$TEST_TEMP_DIR"

  printf 'PASS: %d specification tests, %d skipped\n' "$tests_run" "$tests_skipped"
}

main "$@"

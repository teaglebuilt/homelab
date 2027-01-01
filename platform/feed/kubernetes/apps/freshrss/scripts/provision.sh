#!/bin/sh
# Idempotent FreshRSS provisioning: install, create user, import feeds and
# saved display/reading preferences. Safe to run on every pod start.
# Feeds/users/entries live in Postgres; user prefs live on the data volume.
# This converges a fresh cluster to the desired declarative state with no
# manual UI setup.
set -eu

cd /var/www/FreshRSS

echo "[provision] waiting for postgres at ${DB_HOST}..."
attempt=0
# shellcheck disable=SC2016
until php -r '
  $h = getenv("DB_HOST"); $b = getenv("DB_BASE");
  $u = getenv("DB_USER"); $p = getenv("DB_PASSWORD");
  try { new PDO("pgsql:host=$h;dbname=$b", $u, $p); exit(0); }
  catch (Throwable $e) { exit(1); }
' 2>/dev/null; do
  attempt=$((attempt + 1))
  if [ "$attempt" -ge 60 ]; then
    echo "[provision] postgres not reachable after $attempt attempts" >&2
    exit 1
  fi
  sleep 3
done
echo "[provision] postgres reachable"

# The PVC replaces the image's /data tree. Match the image entrypoint:
# prepare.php creates cache/users/favicons/tokens; access-permissions makes
# them writable for www-data before do-install runs its requirement checks.
echo "[provision] preparing data directories"
php -f ./cli/prepare.php >/dev/null
./cli/access-permissions.sh --only-userdirs

if [ ! -f data/config.php ]; then
  echo "[provision] running do-install"
  ./cli/do-install.php \
    --default-user "${DEFAULT_USER}" \
    --auth-type form \
    --environment production \
    --base-url "${BASE_URL}" \
    --language en \
    --api-enabled \
    --db-type pgsql \
    --db-host "${DB_HOST}" \
    --db-base "${DB_BASE}" \
    --db-user "${DB_USER}" \
    --db-password "${DB_PASSWORD}"
else
  echo "[provision] config.php present; skipping do-install"
fi

if ./cli/list-users.php | grep -Fxq "${DEFAULT_USER}"; then
  echo "[provision] user ${DEFAULT_USER} already exists"
else
  echo "[provision] creating user ${DEFAULT_USER}"
  ./cli/create-user.php \
    --user "${DEFAULT_USER}" \
    --password "${ADMIN_PASSWORD}" \
    --api-password "${ADMIN_API_PASSWORD}" \
    --language en
fi

# Apply declared user preferences (theme, display, reading). Secrets such as
# password hashes stay in the live user config. Array-typed keys cannot be
# set through reconfigure-user.php and are left unchanged. Empty values use
# --value-stdin because --value rejects a blank string.
prefs_file="${PREFS_FILE:-/scripts/user-prefs.json}"
if [ -f "$prefs_file" ]; then
  echo "[provision] applying user preferences from ${prefs_file}"
  prefs_tmp="$(mktemp)"
  # shellcheck disable=SC2016
  php -r '
    $path = $argv[1];
    $raw = file_get_contents($path);
    if ($raw === false) {
      fwrite(STDERR, "unable to read $path\n");
      exit(1);
    }
    $prefs = json_decode($raw, true, 512, JSON_THROW_ON_ERROR);
    if (!is_array($prefs)) {
      fwrite(STDERR, "preferences file must be a JSON object\n");
      exit(1);
    }
    $skip = [
      "passwordHash" => true,
      "apiPasswordHash" => true,
      "feverKey" => true,
      "token" => true,
      "email_validation_token" => true,
      "enabled" => true,
      "is_admin" => true,
    ];
    ksort($prefs);
    foreach ($prefs as $key => $value) {
      if (isset($skip[$key]) || is_array($value) || !is_scalar($value)) {
        continue;
      }
      if (is_bool($value)) {
        $formatted = $value ? "true" : "false";
      } else {
        $formatted = (string) $value;
      }
      echo $key, "\t", $formatted, "\n";
    }
  ' "$prefs_file" > "$prefs_tmp"
  applied=0
  while IFS="$(printf '\t')" read -r key value; do
    [ -n "$key" ] || continue
    if [ -z "$value" ]; then
      printf '%s' "$value" | ./cli/reconfigure-user.php \
        --user "${DEFAULT_USER}" --key "$key" --set --value-stdin
    else
      ./cli/reconfigure-user.php \
        --user "${DEFAULT_USER}" --key "$key" --set --value "$value"
    fi
    applied=$((applied + 1))
  done < "$prefs_tmp"
  rm -f "$prefs_tmp"
  echo "[provision] applied ${applied} user preference keys"
else
  echo "[provision] no user preferences seed found; skipping"
fi

# Import every OPML seed mounted at /opml (feeds are deduplicated by xmlUrl,
# so re-importing on every start is safe and converges to the declared state).
imported=0
for opml in /opml/*.opml; do
  [ -e "$opml" ] || continue
  echo "[provision] importing feeds from ${opml} (idempotent)"
  ./cli/import-for-user.php --user "${DEFAULT_USER}" --filename "${opml}"
  imported=$((imported + 1))
done
[ "$imported" -eq 0 ] && echo "[provision] no OPML seeds found; skipping feed import"

# Same post-install ownership pass the image entrypoint runs.
./cli/access-permissions.sh --only-userdirs

echo "[provision] done"

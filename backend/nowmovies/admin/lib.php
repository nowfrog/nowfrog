<?php
/**
 * NowMovies shared server helpers.
 *
 * Used by admin/update_list.php (the website) and admin/api.php (the native app bridge).
 * No secrets live here: nm_config() loads them from a PHP file outside public_html
 * (see ../config.example.php and ../DEPLOY.md).
 *
 * Target: PHP 7.1+ (no PHP 8-only syntax).
 * Include it with require_once.
 */

define('NM_ROOT', dirname(__DIR__));                       // .../public_html/nowmovies
define('NM_LISTE_DIR', NM_ROOT . '/liste');
define('NM_SCREENSHOTS_DIR', NM_ROOT . '/screenshots');
define('NM_THUMBS_DIR', NM_SCREENSHOTS_DIR . '/_thumbs');
define('NM_LOCK_FILE', __DIR__ . '/.nowmovies-write.lock');
define('NM_FAILURES_FILE', __DIR__ . '/.nowmovies-login-failures.json');
define('NM_META_CACHE_FILE', __DIR__ . '/.nowmovies-meta-cache.json');
define('NM_DEFAULT_COLOR', '#8e8e93');
define('NM_SESSION_MAX_AGE', 604800);                      // 7 days
define('NM_LOGIN_MAX_FAILURES', 10);
define('NM_LOGIN_WINDOW', 900);                            // 15 minutes
define('NM_THUMB_MIN_W', 100);
define('NM_THUMB_MAX_W', 1200);
define('NM_TMDB_BASE', 'https://api.themoviedb.org/3');

// ---------------------------------------------------------------------------
// Responses
// ---------------------------------------------------------------------------

/** Sends a JSON response and stops the script. */
function nm_send_json($status, $data)
{
    if (!headers_sent()) {
        http_response_code((int) $status);
        header('Content-Type: application/json; charset=utf-8');
        header('Cache-Control: no-store');
    }
    $flags = JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES;
    if (defined('JSON_INVALID_UTF8_SUBSTITUTE')) {
        $flags |= JSON_INVALID_UTF8_SUBSTITUTE;
    }
    echo json_encode($data, $flags);
    exit;
}

/** Sends {"error": $message} with the given HTTP status and stops. */
function nm_fail($status, $message)
{
    nm_send_json($status, ['error' => (string) $message]);
}

/** Sends {"ok": true, ...$data} and stops. */
function nm_ok(array $data = [])
{
    nm_send_json(200, array_merge(['ok' => true], $data));
}

function nm_iso8601($timestamp)
{
    return gmdate('Y-m-d\TH:i:s\Z', (int) $timestamp);
}

// ---------------------------------------------------------------------------
// Configuration (secrets live outside public_html)
// ---------------------------------------------------------------------------

/**
 * Returns the config array. Keys: tmdb_api_key, admin_password_hash, token_secret,
 * token_ttl_days (default 180), optional ca_bundle.
 * Answers HTTP 500 {"error":"Server not configured"} when no valid config exists.
 */
function nm_config()
{
    static $cfg = null;
    if ($cfg !== null) {
        return $cfg;
    }

    $candidates = [];
    $env = getenv('NOWMOVIES_CONFIG');
    if (is_string($env) && $env !== '') {
        $candidates[] = $env;
    }
    $candidates[] = dirname(__DIR__, 3) . '/nowmovies-private/config.php';

    $loaded = null;
    foreach ($candidates as $path) {
        if (@is_file($path) && @is_readable($path)) {
            $value = require $path;
            if (is_array($value)) {
                $loaded = $value;
                break;
            }
        }
    }

    if (!is_array($loaded)
        || empty($loaded['tmdb_api_key']) || !is_string($loaded['tmdb_api_key'])
        || empty($loaded['admin_password_hash']) || !is_string($loaded['admin_password_hash'])
        || empty($loaded['token_secret']) || !is_string($loaded['token_secret'])
        || strlen($loaded['token_secret']) < 32) {
        nm_fail(500, 'Server not configured');
    }

    $loaded['token_ttl_days'] = isset($loaded['token_ttl_days']) ? max(1, (int) $loaded['token_ttl_days']) : 180;
    $cfg = $loaded;
    return $cfg;
}

// ---------------------------------------------------------------------------
// HTTP / TMDB (TLS verification ON)
// ---------------------------------------------------------------------------

/**
 * GET $url with TLS verification on and a 10 s timeout.
 * Returns ['status' => int (0 = network failure), 'body' => string|null].
 */
function nm_http_get($url)
{
    $cfg = nm_config();
    $caBundle = (isset($cfg['ca_bundle']) && is_string($cfg['ca_bundle']) && $cfg['ca_bundle'] !== '') ? $cfg['ca_bundle'] : null;

    if (function_exists('curl_init')) {
        $ch = curl_init($url);
        curl_setopt($ch, CURLOPT_RETURNTRANSFER, true);
        curl_setopt($ch, CURLOPT_TIMEOUT, 10);
        curl_setopt($ch, CURLOPT_CONNECTTIMEOUT, 5);
        curl_setopt($ch, CURLOPT_SSL_VERIFYPEER, true);
        curl_setopt($ch, CURLOPT_SSL_VERIFYHOST, 2);
        curl_setopt($ch, CURLOPT_HTTPHEADER, ['Accept: application/json']);
        if ($caBundle !== null) {
            curl_setopt($ch, CURLOPT_CAINFO, $caBundle);
        }
        $body = curl_exec($ch);
        $status = (int) curl_getinfo($ch, CURLINFO_HTTP_CODE);
        curl_close($ch);
        if ($body !== false && $status > 0) {
            return ['status' => $status, 'body' => (string) $body];
        }
    }

    if (in_array('https', stream_get_wrappers(), true)) {
        $ssl = ['verify_peer' => true, 'verify_peer_name' => true];
        if ($caBundle !== null) {
            $ssl['cafile'] = $caBundle;
        }
        $ctx = stream_context_create([
            'ssl' => $ssl,
            'http' => ['timeout' => 10, 'ignore_errors' => true, 'header' => "Accept: application/json\r\n"],
        ]);
        $body = @file_get_contents($url, false, $ctx);
        $status = 0;
        if (isset($http_response_header) && is_array($http_response_header)) {
            foreach ($http_response_header as $line) {
                if (preg_match('~^HTTP/\S+\s+(\d{3})~', $line, $m)) {
                    $status = (int) $m[1]; // the last status line wins (redirects)
                }
            }
        }
        if ($body !== false && $status > 0) {
            return ['status' => $status, 'body' => (string) $body];
        }
    }

    return ['status' => 0, 'body' => null];
}

/** Calls TMDB v3. Returns ['status' => int, 'data' => array|null]. */
function nm_tmdb_get($path, array $params = [])
{
    $cfg = nm_config();
    $params = array_merge(['api_key' => $cfg['tmdb_api_key']], $params);
    $url = NM_TMDB_BASE . $path . '?' . http_build_query($params, '', '&', PHP_QUERY_RFC3986);
    $res = nm_http_get($url);
    $data = null;
    if ($res['body'] !== null) {
        $decoded = json_decode($res['body'], true);
        if (is_array($decoded)) {
            $data = $decoded;
        }
    }
    return ['status' => $res['status'], 'data' => $data];
}

/** Returns a TMDB language code like "en-US" / "it", or null when not valid. */
function nm_sanitize_language($language)
{
    if (!is_string($language)) {
        return null;
    }
    $language = trim($language);
    return preg_match('/^[a-z]{2}(-[A-Z]{2})?$/', $language) ? $language : null;
}

/**
 * TMDB /movie/{id}?append_to_response=external_ids,credits reduced exactly like the
 * original fetchMovieData(): directors {id,name,profile_path}, top-10 cast
 * {id,name,character,profile_path}, credits removed.
 * Returns the record or null; $httpStatus receives the TMDB HTTP status (0 = network failure).
 */
function nm_fetch_movie($tmdbId, $language = null, &$httpStatus = null)
{
    $params = ['append_to_response' => 'external_ids,credits'];
    $language = nm_sanitize_language($language);
    if ($language !== null) {
        $params['language'] = $language;
    }
    $res = nm_tmdb_get('/movie/' . (int) $tmdbId, $params);
    $httpStatus = $res['status'];
    if ($res['status'] !== 200 || !is_array($res['data']) || !isset($res['data']['id'])) {
        return null;
    }
    $data = $res['data'];

    if (isset($data['credits'])) {
        $directors = [];
        $crew = (isset($data['credits']['crew']) && is_array($data['credits']['crew'])) ? $data['credits']['crew'] : [];
        foreach ($crew as $person) {
            if (isset($person['job']) && $person['job'] === 'Director') {
                $directors[] = [
                    'id' => $person['id'],
                    'name' => $person['name'],
                    'profile_path' => isset($person['profile_path']) ? $person['profile_path'] : null,
                ];
            }
        }
        $castSource = (isset($data['credits']['cast']) && is_array($data['credits']['cast'])) ? $data['credits']['cast'] : [];
        $cast = [];
        foreach (array_slice($castSource, 0, 10) as $person) {
            $cast[] = [
                'id' => $person['id'],
                'name' => $person['name'],
                'character' => isset($person['character']) ? $person['character'] : '',
                'profile_path' => isset($person['profile_path']) ? $person['profile_path'] : null,
            ];
        }
        $data['directors'] = $directors;
        $data['cast'] = $cast;
        unset($data['credits']);
    }

    return $data;
}

// ---------------------------------------------------------------------------
// Global write lock
// ---------------------------------------------------------------------------

/** Re-entrant exclusive lock shared by every writer (website + app). */
function nm_lock_state($op)
{
    static $fp = null;
    static $depth = 0;

    if ($op === 'acquire') {
        if ($fp !== null) {
            $depth++;
            return;
        }
        $handle = @fopen(NM_LOCK_FILE, 'c');
        if ($handle === false) {
            // Fallback when admin/ is not writable: liste/ must be writable anyway.
            $handle = @fopen(NM_LISTE_DIR . '/.nowmovies-write.lock', 'c');
        }
        if ($handle === false) {
            nm_fail(500, 'Cannot open the write lock file');
        }
        if (!flock($handle, LOCK_EX)) {
            fclose($handle);
            nm_fail(500, 'Cannot acquire the write lock');
        }
        $fp = $handle;
        $depth = 1;
        return;
    }

    if ($op === 'release') {
        if ($fp === null) {
            return;
        }
        $depth--;
        if ($depth > 0) {
            return;
        }
        flock($fp, LOCK_UN);
        fclose($fp);
        $fp = null;
        $depth = 0;
    }
}

/** Takes the lock; it is released by nm_lock_release() or automatically when the request ends. */
function nm_lock_acquire()
{
    nm_lock_state('acquire');
}

function nm_lock_release()
{
    nm_lock_state('release');
}

/** Runs $fn while holding the global write lock and returns its result. */
function nm_with_lock(callable $fn)
{
    nm_lock_acquire();
    try {
        return $fn();
    } finally {
        nm_lock_release();
    }
}

// ---------------------------------------------------------------------------
// Atomic JSON files
// ---------------------------------------------------------------------------

/**
 * Writes $value as pretty JSON to "$path.tmp-<random>" then rename()s it over $path.
 * The previous version is copied to "$path.bak" first (one generation).
 */
function nm_write_json_atomic($path, $value)
{
    $flags = JSON_PRETTY_PRINT | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES;
    if (defined('JSON_INVALID_UTF8_SUBSTITUTE')) {
        $flags |= JSON_INVALID_UTF8_SUBSTITUTE;
    }
    $json = json_encode($value, $flags);
    if ($json === false) {
        nm_fail(500, 'Cannot encode JSON for ' . basename($path));
    }

    $tmp = $path . '.tmp-' . bin2hex(random_bytes(6));
    $written = @file_put_contents($tmp, $json);
    if ($written === false || $written !== strlen($json)) {
        @unlink($tmp);
        nm_fail(500, 'Cannot write ' . basename($path));
    }
    @chmod($tmp, 0644);

    if (is_file($path)) {
        @copy($path, $path . '.bak');
    }
    if (!@rename($tmp, $path)) {
        @unlink($tmp);
        nm_fail(500, 'Cannot replace ' . basename($path));
    }
    clearstatcache(true, $path);
}

/** Moves a file aside to "$path.bak" (used when a list is deleted). */
function nm_retire_file($path)
{
    if (!is_file($path)) {
        return false;
    }
    if (@rename($path, $path . '.bak')) {
        return true;
    }
    return @unlink($path);
}

// ---------------------------------------------------------------------------
// Lists
// ---------------------------------------------------------------------------

/** Lowercases and strips everything outside [a-z0-9_-]. */
function nm_sanitize_slug($raw)
{
    if (!is_string($raw) && !is_int($raw)) {
        return '';
    }
    return preg_replace('/[^a-z0-9_-]/', '', strtolower(trim((string) $raw)));
}

/** Slug from a display name like the website does: lowercase, spaces -> _, keep [a-z0-9_]. */
function nm_slug_from_name($name)
{
    if (!is_string($name)) {
        return '';
    }
    return preg_replace('/[^a-z0-9_]/', '', preg_replace('/\s+/', '_', strtolower(trim($name))));
}

/** A slug that may safely become liste/<slug>.json ("manifest" is reserved). */
function nm_valid_slug($slug)
{
    return is_string($slug) && $slug !== 'manifest' && preg_match('/^[a-z0-9_-]{1,100}$/', $slug) === 1;
}

function nm_list_path($slug)
{
    return NM_LISTE_DIR . '/' . $slug . '.json';
}

function nm_manifest_path()
{
    return NM_LISTE_DIR . '/manifest.json';
}

/**
 * Reads a list file. Missing file, empty file, [] and {} all mean "empty list".
 * A file that exists but cannot be decoded is an error (strict) so that a write never
 * replaces a damaged list with an almost empty one; non-strict returns null instead.
 */
function nm_read_list_file($path, $strict = true)
{
    if (!is_file($path)) {
        return [];
    }
    $raw = @file_get_contents($path);
    if ($raw === false) {
        if ($strict) {
            nm_fail(500, 'Cannot read ' . basename($path));
        }
        return null;
    }
    if (trim($raw) === '') {
        return [];
    }
    $data = json_decode($raw, true);
    if (!is_array($data)) {
        if ($strict) {
            nm_fail(500, 'List file is damaged: ' . basename($path));
        }
        return null;
    }
    return $data;
}

/** Saves a list; an empty list is written as {} (JSON object), never []. */
function nm_save_list_file($path, array $data)
{
    nm_write_json_atomic($path, empty($data) ? new stdClass() : $data);
}

function nm_load_list($slug)
{
    return nm_read_list_file(nm_list_path($slug));
}

function nm_save_list($slug, array $data)
{
    nm_save_list_file(nm_list_path($slug), $data);
}

// ---------------------------------------------------------------------------
// Manifest
// ---------------------------------------------------------------------------

/** Normalises one manifest item (legacy string or object). Returns null for junk. */
function nm_normalize_manifest_entry($item)
{
    if (is_string($item)) {
        $slug = $item;
        $item = [];
    } elseif (is_array($item)) {
        $slug = isset($item['slug']) && is_string($item['slug']) ? $item['slug'] : '';
    } else {
        return null;
    }
    if ($slug === '') {
        return null;
    }
    $name = (isset($item['name']) && is_string($item['name']) && trim($item['name']) !== '') ? $item['name'] : null;
    return [
        'slug' => $slug,
        'name' => $name,
        'description' => (isset($item['description']) && is_string($item['description'])) ? $item['description'] : '',
        'color' => (isset($item['color']) && is_string($item['color']) && $item['color'] !== '') ? $item['color'] : NM_DEFAULT_COLOR,
        'protected' => !empty($item['protected']),
    ];
}

/** Loads manifest.json as a list of {slug,name,description,color,protected}, order preserved. */
function nm_load_manifest()
{
    $path = nm_manifest_path();
    if (!is_file($path)) {
        return [];
    }
    $raw = @file_get_contents($path);
    if ($raw === false) {
        nm_fail(500, 'Cannot read manifest.json');
    }
    if (trim($raw) === '') {
        return [];
    }
    $data = json_decode($raw, true);
    if (!is_array($data)) {
        nm_fail(500, 'manifest.json is damaged');
    }
    $out = [];
    foreach ($data as $item) {
        $entry = nm_normalize_manifest_entry($item);
        if ($entry !== null) {
            $out[] = $entry;
        }
    }
    return $out;
}

/**
 * Saves the manifest keeping slug, name (only when set), description, color and
 * protected (only when true). Order preserved.
 */
function nm_save_manifest(array $manifest)
{
    $clean = [];
    foreach ($manifest as $item) {
        $entry = nm_normalize_manifest_entry($item);
        if ($entry === null) {
            continue;
        }
        $out = ['slug' => $entry['slug']];
        if ($entry['name'] !== null) {
            $out['name'] = $entry['name'];
        }
        $out['description'] = $entry['description'];
        $out['color'] = $entry['color'];
        if ($entry['protected']) {
            $out['protected'] = true;
        }
        $clean[] = $out;
    }
    nm_write_json_atomic(nm_manifest_path(), $clean);
}

/** Index of $slug in the manifest, or -1. */
function nm_manifest_index(array $manifest, $slug)
{
    foreach ($manifest as $i => $entry) {
        if (isset($entry['slug']) && $entry['slug'] === $slug) {
            return $i;
        }
    }
    return -1;
}

function nm_manifest_slugs(array $manifest)
{
    $slugs = [];
    foreach ($manifest as $entry) {
        if (isset($entry['slug']) && nm_valid_slug($entry['slug'])) {
            $slugs[] = $entry['slug'];
        }
    }
    return $slugs;
}

/** Public shape of a manifest entry. */
function nm_list_public_entry(array $entry)
{
    $e = nm_normalize_manifest_entry($entry);
    return [
        'slug' => $e['slug'],
        'name' => $e['name'],
        'description' => $e['description'],
        'color' => $e['color'],
        'protected' => $e['protected'],
    ];
}

/** The original randomListColor() palette. */
function nm_random_list_color()
{
    $colors = ['#007aff', '#34c759', '#ff3b30', '#ff9500', '#af52de', '#5ac8fa', '#ffcc00', '#30d158', '#ff6482', '#5856d6', '#00c7be', '#ff2d55'];
    return $colors[array_rand($colors)];
}

function nm_valid_color($color)
{
    return is_string($color) && preg_match('/^#[0-9a-fA-F]{6}$/', $color) === 1;
}

// ---------------------------------------------------------------------------
// Films across lists
// ---------------------------------------------------------------------------

/** Union of two path arrays, order kept, strings only. */
function nm_union(array $a, array $b)
{
    $out = [];
    foreach (array_merge($a, $b) as $v) {
        if (is_string($v) && $v !== '' && !in_array($v, $out, true)) {
            $out[] = $v;
        }
    }
    return $out;
}

/**
 * Scans every manifest list for $tmdbId.
 * Returns ['lists' => [slugs], 'first' => record|null, 'rating' => normalized|null,
 *          'screenshots' => union, 'records' => [slug => record]].
 */
function nm_find_film($tmdbId, $manifest = null)
{
    if ($manifest === null) {
        $manifest = nm_load_manifest();
    }
    $tmdbId = (int) $tmdbId;
    $res = ['lists' => [], 'first' => null, 'rating' => null, 'screenshots' => [], 'records' => []];
    foreach (nm_manifest_slugs($manifest) as $slug) {
        $list = nm_load_list($slug);
        if (!isset($list[$tmdbId]) || !is_array($list[$tmdbId])) {
            continue;
        }
        $rec = $list[$tmdbId];
        $res['lists'][] = $slug;
        $res['records'][$slug] = $rec;
        if ($res['first'] === null) {
            $res['first'] = $rec;
        }
        if ($res['rating'] === null && isset($rec['your-rating'])) {
            $res['rating'] = nm_normalize_rating($rec['your-rating']);
        }
        if (isset($rec['screenshots']) && is_array($rec['screenshots'])) {
            $res['screenshots'] = nm_union($res['screenshots'], $rec['screenshots']);
        }
        unset($list);
    }
    return $res;
}

// ---------------------------------------------------------------------------
// Ratings and dates
// ---------------------------------------------------------------------------

/**
 * "7", "7.5", "7,5", "7/10", "  8 ", 7, 7.5 -> "7" / "7.5" (max one decimal, clamped 0..10).
 * "", "-", null and anything unparsable -> null.
 */
function nm_normalize_rating($raw)
{
    if ($raw === null || is_bool($raw)) {
        return null;
    }
    if (is_int($raw) || is_float($raw)) {
        $num = (float) $raw;
    } elseif (is_string($raw)) {
        $s = str_replace(',', '.', trim($raw));
        if ($s === '' || $s === '-') {
            return null;
        }
        if (!preg_match('~^(\d+(?:\.\d*)?|\.\d+)(?:\s*/\s*10)?$~', $s, $m)) {
            return null;
        }
        $num = (float) $m[1];
    } else {
        return null;
    }
    if (!is_finite($num)) {
        return null;
    }
    $num = round($num, 1);
    if ($num < 0) {
        $num = 0.0;
    }
    if ($num > 10) {
        $num = 10.0;
    }
    if (abs($num - round($num)) < 0.00001) {
        return (string) (int) round($num);
    }
    return number_format($num, 1, '.', '');
}

/** True for a real calendar date written as YYYY-MM-DD. */
function nm_valid_date($s)
{
    if (!is_string($s) || !preg_match('/^(\d{4})-(\d{2})-(\d{2})$/', $s, $m)) {
        return false;
    }
    return checkdate((int) $m[2], (int) $m[3], (int) $m[1]);
}

// ---------------------------------------------------------------------------
// Auth: sessions, Bearer tokens, CSRF, login throttling
// ---------------------------------------------------------------------------

function nm_is_https()
{
    if (!empty($_SERVER['HTTPS']) && strtolower((string) $_SERVER['HTTPS']) !== 'off') {
        return true;
    }
    if (!empty($_SERVER['HTTP_X_FORWARDED_PROTO']) && strtolower((string) $_SERVER['HTTP_X_FORWARDED_PROTO']) === 'https') {
        return true;
    }
    return isset($_SERVER['SERVER_PORT']) && (int) $_SERVER['SERVER_PORT'] === 443;
}

/** session_start() with safer cookie flags (HttpOnly, Secure on HTTPS, SameSite=Lax). */
function nm_session_start()
{
    if (session_status() === PHP_SESSION_ACTIVE || headers_sent()) {
        return;
    }
    @ini_set('session.cookie_httponly', '1');
    @ini_set('session.use_strict_mode', '1');
    if (nm_is_https()) {
        @ini_set('session.cookie_secure', '1');
    }
    if (PHP_VERSION_ID >= 70300) {
        @ini_set('session.cookie_samesite', 'Lax');
    }
    session_start();
}

function nm_b64url_encode($bin)
{
    return rtrim(strtr(base64_encode($bin), '+/', '-_'), '=');
}

function nm_b64url_decode($s)
{
    if (!is_string($s) || !preg_match('/^[A-Za-z0-9_-]*$/', $s)) {
        return false;
    }
    $s = strtr($s, '-_', '+/');
    $pad = strlen($s) % 4;
    if ($pad) {
        $s .= str_repeat('=', 4 - $pad);
    }
    return base64_decode($s, true);
}

/** Issues an admin token. Returns ['token' => string, 'exp' => unix int]. */
function nm_token_issue()
{
    $cfg = nm_config();
    $now = time();
    $exp = $now + $cfg['token_ttl_days'] * 86400;
    $payload = nm_b64url_encode(json_encode(['sub' => 'admin', 'iat' => $now, 'exp' => $exp]));
    $sig = nm_b64url_encode(hash_hmac('sha256', $payload, $cfg['token_secret'], true));
    return ['token' => $payload . '.' . $sig, 'exp' => $exp];
}

/** Returns the token payload when the signature and expiry are valid, else null. */
function nm_token_verify($token)
{
    if (!is_string($token) || $token === '' || strlen($token) > 2048) {
        return null;
    }
    $parts = explode('.', $token);
    if (count($parts) !== 2) {
        return null;
    }
    $cfg = nm_config();
    $expected = nm_b64url_encode(hash_hmac('sha256', $parts[0], $cfg['token_secret'], true));
    if (!hash_equals($expected, $parts[1])) {
        return null;
    }
    $json = nm_b64url_decode($parts[0]);
    if ($json === false) {
        return null;
    }
    $payload = json_decode($json, true);
    if (!is_array($payload) || !isset($payload['sub'], $payload['exp']) || $payload['sub'] !== 'admin') {
        return null;
    }
    if ((int) $payload['exp'] <= time()) {
        return null;
    }
    return $payload;
}

/** Raw Authorization header; Bluehost/CGI often moves or strips it. */
function nm_authorization_header()
{
    foreach (['HTTP_AUTHORIZATION', 'REDIRECT_HTTP_AUTHORIZATION'] as $key) {
        if (!empty($_SERVER[$key])) {
            return (string) $_SERVER[$key];
        }
    }
    if (function_exists('apache_request_headers')) {
        $headers = apache_request_headers();
        if (is_array($headers)) {
            foreach ($headers as $name => $value) {
                if (strcasecmp((string) $name, 'Authorization') === 0 && (string) $value !== '') {
                    return (string) $value;
                }
            }
        }
    }
    return '';
}

/** The Bearer token of this request (or the X-NowMovies-Token fallback header), or null. */
function nm_bearer_token()
{
    $header = trim(nm_authorization_header());
    if ($header !== '' && preg_match('/^Bearer\s+(\S+)$/i', $header, $m)) {
        return $m[1];
    }
    if (!empty($_SERVER['HTTP_X_NOWMOVIES_TOKEN'])) {
        return trim((string) $_SERVER['HTTP_X_NOWMOVIES_TOKEN']);
    }
    return null;
}

/** Valid token payload of this request, or null. */
function nm_bearer_payload()
{
    static $done = false;
    static $payload = null;
    if (!$done) {
        $done = true;
        $token = nm_bearer_token();
        $payload = ($token === null) ? null : nm_token_verify($token);
    }
    return $payload;
}

/**
 * login_time of a valid admin session (less than 7 days old), or null.
 * Only touches the session when one exists (cookie sent or already started).
 * An expired admin session is logged out.
 */
function nm_session_login_time()
{
    if (session_status() !== PHP_SESSION_ACTIVE) {
        if (!isset($_COOKIE[session_name()])) {
            return null;
        }
        nm_session_start();
        if (session_status() !== PHP_SESSION_ACTIVE) {
            return null;
        }
    }
    if (empty($_SESSION['admin'])) {
        return null;
    }
    $loginTime = isset($_SESSION['login_time']) ? (int) $_SESSION['login_time'] : 0;
    if ($loginTime <= 0 || (time() - $loginTime) >= NM_SESSION_MAX_AGE) {
        unset($_SESSION['admin'], $_SESSION['login_time']);
        return null;
    }
    return $loginTime;
}

/** 'bearer', 'session' or null. */
function nm_auth_method()
{
    if (nm_bearer_payload() !== null) {
        return 'bearer';
    }
    if (nm_session_login_time() !== null) {
        return 'session';
    }
    return null;
}

function nm_is_admin()
{
    return nm_auth_method() !== null;
}

/** Unix time at which the current authentication expires, or null. */
function nm_auth_expires_at()
{
    $payload = nm_bearer_payload();
    if ($payload !== null) {
        return (int) $payload['exp'];
    }
    $loginTime = nm_session_login_time();
    if ($loginTime !== null) {
        return $loginTime + NM_SESSION_MAX_AGE;
    }
    return null;
}

/**
 * CSRF guard for cookie (session) requests: when an Origin header is present its host
 * must equal the Host header, otherwise 403. Callers skip it for Bearer requests.
 */
function nm_csrf_guard()
{
    if (!isset($_SERVER['HTTP_ORIGIN']) || (string) $_SERVER['HTTP_ORIGIN'] === '') {
        return;
    }
    $origin = parse_url((string) $_SERVER['HTTP_ORIGIN']);
    $originHost = (is_array($origin) && isset($origin['host'])) ? strtolower($origin['host']) : '';
    $host = isset($_SERVER['HTTP_HOST']) ? strtolower((string) $_SERVER['HTTP_HOST']) : '';
    $host = preg_replace('/:\d+$/', '', $host);
    if ($originHost === '' || $originHost !== $host) {
        nm_fail(403, 'Cross-origin request refused');
    }
}

function nm_client_key()
{
    $ip = isset($_SERVER['REMOTE_ADDR']) ? (string) $_SERVER['REMOTE_ADDR'] : 'unknown';
    return hash('sha256', $ip);
}

/**
 * Opens the failures file under its own flock, prunes entries older than the window,
 * lets $fn change the data (by reference) and writes it back. Fails open (returns null)
 * when the file cannot be opened.
 */
function nm_login_failures_update(callable $fn)
{
    $fp = @fopen(NM_FAILURES_FILE, 'c+');
    if ($fp === false) {
        return null;
    }
    if (!flock($fp, LOCK_EX)) {
        fclose($fp);
        return null;
    }
    $raw = stream_get_contents($fp);
    $data = json_decode(($raw === false || $raw === '') ? '{}' : $raw, true);
    if (!is_array($data)) {
        $data = [];
    }
    $cutoff = time() - NM_LOGIN_WINDOW;
    foreach ($data as $key => $times) {
        if (!is_array($times)) {
            unset($data[$key]);
            continue;
        }
        $kept = [];
        foreach ($times as $t) {
            if (is_int($t) && $t > $cutoff) {
                $kept[] = $t;
            }
        }
        if (empty($kept)) {
            unset($data[$key]);
        } else {
            $data[$key] = $kept;
        }
    }

    $result = $fn($data);

    ftruncate($fp, 0);
    rewind($fp);
    fwrite($fp, json_encode(empty($data) ? new stdClass() : $data));
    fflush($fp);
    flock($fp, LOCK_UN);
    fclose($fp);
    return $result;
}

/** 429 {"error":"Too many attempts, try again later"} after 10 failures in 15 minutes. */
function nm_login_throttle_check()
{
    $key = nm_client_key();
    $count = nm_login_failures_update(function (array &$data) use ($key) {
        return isset($data[$key]) ? count($data[$key]) : 0;
    });
    if ($count !== null && $count >= NM_LOGIN_MAX_FAILURES) {
        nm_fail(429, 'Too many attempts, try again later');
    }
}

function nm_login_record_failure()
{
    $key = nm_client_key();
    nm_login_failures_update(function (array &$data) use ($key) {
        if (!isset($data[$key])) {
            $data[$key] = [];
        }
        $data[$key][] = time();
        return null;
    });
}

function nm_login_clear()
{
    $key = nm_client_key();
    nm_login_failures_update(function (array &$data) use ($key) {
        unset($data[$key]);
        return null;
    });
}

// ---------------------------------------------------------------------------
// Screenshots
// ---------------------------------------------------------------------------

/**
 * Absolute path for a relative "screenshots/<digits>/<[A-Za-z0-9._-]+>" path, or null.
 * The file does not need to exist.
 */
function nm_screenshot_abs_path($path)
{
    if (!is_string($path) || !preg_match('~^screenshots/(\d+)/([A-Za-z0-9._-]+)$~', $path, $m)) {
        return null;
    }
    if ($m[2][0] === '.') {
        return null;
    }
    return NM_ROOT . '/' . $path;
}

/** Real path of an existing screenshot, checked to resolve under screenshots/, or null. */
function nm_screenshot_existing_file($path)
{
    $abs = nm_screenshot_abs_path($path);
    if ($abs === null || !is_file($abs)) {
        return null;
    }
    $real = realpath($abs);
    $base = realpath(NM_SCREENSHOTS_DIR);
    if ($real === false || $base === false || strpos($real, $base . DIRECTORY_SEPARATOR) !== 0) {
        return null;
    }
    return $real;
}

/** The tmdb id folder of a screenshot path ("screenshots/123/x.png" -> 123), or 0. */
function nm_screenshot_film_id($path)
{
    if (is_string($path) && preg_match('~^screenshots/(\d+)/~', $path, $m)) {
        return (int) $m[1];
    }
    return 0;
}

function nm_thumb_cache_path($path, $width)
{
    return NM_THUMBS_DIR . '/' . md5($path . $width) . '.jpg';
}

/** Deletes a screenshot file, its cached thumbnails and its folder when empty. */
function nm_delete_screenshot_file($path)
{
    $file = nm_screenshot_existing_file($path);
    $deleted = false;
    if ($file !== null) {
        $deleted = @unlink($file);
        @rmdir(dirname($file)); // only succeeds when the folder is now empty
    }
    if (is_dir(NM_THUMBS_DIR)) {
        for ($w = NM_THUMB_MIN_W; $w <= NM_THUMB_MAX_W; $w++) {
            $thumb = nm_thumb_cache_path($path, $w);
            if (is_file($thumb)) {
                @unlink($thumb);
            }
        }
    }
    return $deleted;
}

// ---------------------------------------------------------------------------
// Uploads (shared by api.php upload_screenshots and update_list.php add)
// ---------------------------------------------------------------------------

/** Normalises $_FILES[$field] (single or array upload) into a list of files. */
function nm_collect_uploads($field)
{
    if (!isset($_FILES[$field]) || !is_array($_FILES[$field])) {
        return [];
    }
    $f = $_FILES[$field];
    $files = [];
    if (is_array($f['name'])) {
        $n = count($f['name']);
        for ($i = 0; $i < $n; $i++) {
            if (!isset($f['name'][$i]) || $f['name'][$i] === '') {
                continue;
            }
            $files[] = [
                'name' => (string) $f['name'][$i],
                'tmp_name' => (string) $f['tmp_name'][$i],
                'error' => (int) $f['error'][$i],
                'size' => (int) $f['size'][$i],
            ];
        }
    } elseif (isset($f['name']) && $f['name'] !== '') {
        $files[] = [
            'name' => (string) $f['name'],
            'tmp_name' => (string) $f['tmp_name'],
            'error' => (int) $f['error'],
            'size' => (int) $f['size'],
        ];
    }
    return $files;
}

function nm_upload_extension($name)
{
    return strtolower((string) pathinfo((string) $name, PATHINFO_EXTENSION));
}

/** Allowed extension AND the content looks like an image (getimagesize, or HEIC ftyp box). */
function nm_is_allowed_image($tmpPath, $name)
{
    $ext = nm_upload_extension($name);
    if (!in_array($ext, ['jpg', 'jpeg', 'png', 'heic', 'heif', 'webp'], true)) {
        return false;
    }
    $types = [IMAGETYPE_JPEG, IMAGETYPE_PNG];
    if (defined('IMAGETYPE_WEBP')) {
        $types[] = IMAGETYPE_WEBP;
    }
    $info = @getimagesize($tmpPath);
    if ($info !== false && in_array((int) $info[2], $types, true)) {
        return true;
    }
    if ($ext === 'heic' || $ext === 'heif') {
        $head = (string) @file_get_contents($tmpPath, false, null, 0, 16);
        return strlen($head) >= 12 && substr($head, 4, 4) === 'ftyp';
    }
    return false;
}

/** Same sanitising as the original upload code, keeping the extension. */
function nm_safe_upload_name($name)
{
    $ext = nm_upload_extension($name);
    $base = (string) pathinfo(basename((string) $name), PATHINFO_FILENAME);
    // No dots left in the base name: "x.php.jpg" becomes "x_php.jpg" (no double extensions)
    $base = str_replace('.', '_', preg_replace('/[^a-zA-Z0-9._-]/', '', $base));
    if ($base === '') {
        $base = 'image';
    }
    if (strlen($base) > 100) {
        $base = substr($base, 0, 100);
    }
    return $base . '.' . $ext;
}

/** Name of a file in $dir with the same bytes as $tmpPath (makes replayed uploads idempotent), or null. */
function nm_find_duplicate_file($dir, $tmpPath)
{
    if (!is_dir($dir)) {
        return null;
    }
    $size = @filesize($tmpPath);
    $hash = null;
    foreach ((array) @scandir($dir) as $entry) {
        if (!is_string($entry) || $entry === '' || $entry[0] === '.') {
            continue;
        }
        $candidate = $dir . '/' . $entry;
        if (!is_file($candidate) || @filesize($candidate) !== $size) {
            continue;
        }
        if ($hash === null) {
            $hash = md5_file($tmpPath);
        }
        if ($hash !== false && md5_file($candidate) === $hash) {
            return $entry;
        }
    }
    return null;
}

<?php
/**
 * NowMovies bridge API for the native app.
 *
 *   action: $_GET['action'] or body field "action"
 *   body:   JSON when Content-Type is application/json, otherwise $_POST (multipart for uploads)
 *   auth:   "Authorization: Bearer <token>" (from token_login), the X-NowMovies-Token header
 *           as a fallback, or the website's PHP session cookie (CSRF-checked on writes)
 *
 * Every answer is JSON ({"ok": true, ...} or {"error": "..."} with a real HTTP status),
 * except "thumb", which returns an image or a redirect. Action table: ../DEPLOY.md.
 * Target: PHP 7.1+.
 */

require_once __DIR__ . '/lib.php';

@ini_set('display_errors', '0');

try {
    nm_api_main();
} catch (Throwable $e) {
    nm_fail(500, 'Internal server error');
}

function nm_api_main()
{
    $method = isset($_SERVER['REQUEST_METHOD']) ? strtoupper((string) $_SERVER['REQUEST_METHOD']) : 'GET';
    $body = nm_api_read_body($method);

    $action = '';
    if (isset($_GET['action']) && is_string($_GET['action'])) {
        $action = $_GET['action'];
    } elseif (isset($body['action']) && is_string($body['action'])) {
        $action = $body['action'];
    }
    $action = strtolower(trim($action));

    $in = array_merge($_GET, $body);
    unset($in['action']);

    // action => [is_write (POST only), needs_auth]
    $table = [
        'token_login'        => [true,  false],
        'whoami'             => [false, false],
        'lists_meta'         => [false, false],
        'movie'              => [false, false],
        'thumb'              => [false, false],
        'tmdb_search'        => [false, true],
        'tmdb_movie'         => [false, true],
        'resolve'            => [false, true],
        'tmdb_now_playing'   => [false, true],
        'add'                => [true,  true],
        'move'               => [true,  true],
        'remove'             => [true,  true],
        'remove_everywhere'  => [true,  true],
        'set_rating'         => [true,  true],
        'set_added_date'     => [true,  true],
        'upload_screenshots' => [true,  true],
        'delete_screenshot'  => [true,  true],
        'create_list'        => [true,  true],
        'update_list'        => [true,  true],
        'delete_list'        => [true,  true],
        'reorder_lists'      => [true,  true],
        'refresh_metadata'   => [true,  true],
    ];

    if ($action === '') {
        nm_fail(400, 'Missing action');
    }
    if (!isset($table[$action])) {
        nm_fail(400, 'Unknown action');
    }
    $isWrite = $table[$action][0];
    $needsAuth = $table[$action][1];

    if ($isWrite && $method !== 'POST') {
        header('Allow: POST');
        nm_fail(405, 'Method not allowed, use POST');
    }
    if (!$isWrite && !in_array($method, ['GET', 'HEAD', 'POST'], true)) {
        header('Allow: GET, POST');
        nm_fail(405, 'Method not allowed');
    }

    if ($needsAuth) {
        $auth = nm_auth_method();
        if ($auth === null) {
            nm_fail(401, 'Not logged in or token invalid');
        }
        if ($auth === 'session' && $isWrite) {
            nm_csrf_guard();
        }
    }

    // whoami reads the session itself; everybody else must not hold the session lock.
    if ($action !== 'whoami' && session_status() === PHP_SESSION_ACTIVE) {
        session_write_close();
    }

    $handler = 'nm_api_' . $action;
    $handler($in);
}

/** Decoded request body: JSON object for application/json, otherwise $_POST. */
function nm_api_read_body($method)
{
    if ($method === 'GET' || $method === 'HEAD') {
        return [];
    }
    $ctype = '';
    if (isset($_SERVER['CONTENT_TYPE'])) {
        $ctype = (string) $_SERVER['CONTENT_TYPE'];
    } elseif (isset($_SERVER['HTTP_CONTENT_TYPE'])) {
        $ctype = (string) $_SERVER['HTTP_CONTENT_TYPE'];
    }
    if (stripos($ctype, 'application/json') !== false) {
        $raw = file_get_contents('php://input');
        if ($raw === false || trim($raw) === '') {
            return [];
        }
        $data = json_decode($raw, true);
        if (!is_array($data)) {
            nm_fail(400, 'Invalid JSON body');
        }
        return $data;
    }
    if (empty($_POST) && empty($_FILES) && stripos($ctype, 'multipart/form-data') !== false
        && isset($_SERVER['CONTENT_LENGTH']) && (int) $_SERVER['CONTENT_LENGTH'] > 0) {
        nm_fail(400, 'Request body larger than the server upload limit');
    }
    return $_POST;
}

// ---------------------------------------------------------------------------
// Input helpers
// ---------------------------------------------------------------------------

/** Trimmed string parameter, $default when absent or null; 400 when not a scalar. */
function nm_in_str(array $in, $key, $default = null)
{
    if (!array_key_exists($key, $in) || $in[$key] === null) {
        return $default;
    }
    if (is_array($in[$key]) || is_object($in[$key])) {
        nm_fail(400, 'Invalid ' . $key);
    }
    if (is_bool($in[$key])) {
        return $in[$key] ? '1' : '0';
    }
    return trim((string) $in[$key]);
}

/** Positive integer id from an int or a digit string; 400 otherwise. */
function nm_parse_id($value, $key)
{
    $id = 0;
    if (is_int($value)) {
        $id = $value;
    } elseif (is_float($value) && floor($value) === $value) {
        $id = (int) $value;
    } elseif (is_string($value) && preg_match('/^\s*(\d{1,10})\s*$/', $value, $m)) {
        $id = (int) $m[1];
    }
    if ($id <= 0) {
        nm_fail(400, 'Invalid ' . $key);
    }
    return $id;
}

function nm_in_id(array $in, $key)
{
    if (!isset($in[$key])) {
        nm_fail(400, 'Missing ' . $key);
    }
    return nm_parse_id($in[$key], $key);
}

/** id from "id" or "tmdb_id". */
function nm_in_movie_id(array $in)
{
    return isset($in['id']) ? nm_in_id($in, 'id') : nm_in_id($in, 'tmdb_id');
}

/** Sanitised list slug; 400 when missing or invalid. */
function nm_in_slug(array $in, $key)
{
    $raw = nm_in_str($in, $key, '');
    if ($raw === '') {
        nm_fail(400, 'Missing ' . $key);
    }
    $slug = nm_sanitize_slug($raw);
    if (!nm_valid_slug($slug)) {
        nm_fail(400, 'Invalid ' . $key);
    }
    return $slug;
}

/**
 * Rating parameter: returns [present, value]. Absent -> [false, null].
 * null / "" / "-" -> [true, null] (clear). Unparsable -> 400. Otherwise normalised.
 */
function nm_in_rating(array $in, $key)
{
    if (!array_key_exists($key, $in)) {
        return [false, null];
    }
    $raw = $in[$key];
    if ($raw === null) {
        return [true, null];
    }
    if (is_string($raw) && (trim($raw) === '' || trim($raw) === '-')) {
        return [true, null];
    }
    if (!is_string($raw) && !is_int($raw) && !is_float($raw)) {
        nm_fail(400, 'Invalid ' . $key);
    }
    $rating = nm_normalize_rating($raw);
    if ($rating === null) {
        nm_fail(400, 'Invalid ' . $key . ' (use a number from 0 to 10)');
    }
    return [true, $rating];
}

/** Date parameter: null when absent/null/empty, YYYY-MM-DD otherwise; 400 when invalid. */
function nm_in_date(array $in, $key)
{
    $raw = nm_in_str($in, $key, '');
    if ($raw === '') {
        return null;
    }
    if (!nm_valid_date($raw)) {
        nm_fail(400, 'Invalid ' . $key . ' (use YYYY-MM-DD)');
    }
    return $raw;
}

/** Colour "#rrggbb" (lowercased) or null when absent; 400 when invalid. */
function nm_in_color(array $in, $key)
{
    $raw = nm_in_str($in, $key, '');
    if ($raw === '') {
        return null;
    }
    if (!nm_valid_color($raw)) {
        nm_fail(400, 'Invalid ' . $key . ' (use #rrggbb)');
    }
    return strtolower($raw);
}

function nm_in_language(array $in, $default)
{
    $raw = nm_in_str($in, 'language', '');
    if ($raw === '') {
        return $default;
    }
    $lang = nm_sanitize_language($raw);
    if ($lang === null) {
        nm_fail(400, 'Invalid language (use e.g. en-US)');
    }
    return $lang;
}

function nm_in_bool(array $in, $key, $default)
{
    if (!array_key_exists($key, $in) || $in[$key] === null) {
        return $default;
    }
    $v = $in[$key];
    if (is_bool($v)) {
        return $v;
    }
    if (is_int($v)) {
        return $v !== 0;
    }
    if (is_string($v)) {
        return in_array(strtolower(trim($v)), ['1', 'true', 'yes', 'on'], true);
    }
    return $default;
}

function nm_tmdb_failure($httpStatus)
{
    if ($httpStatus === 404) {
        nm_fail(404, 'Movie not found on TMDB');
    }
    nm_fail(502, 'TMDB request failed');
}

// ---------------------------------------------------------------------------
// Auth actions
// ---------------------------------------------------------------------------

function nm_api_token_login(array $in)
{
    nm_login_throttle_check();
    $password = (isset($in['password']) && is_string($in['password'])) ? $in['password'] : '';
    $cfg = nm_config();
    if ($password === '' || !password_verify($password, $cfg['admin_password_hash'])) {
        nm_login_record_failure();
        sleep(2);
        nm_fail(401, 'Wrong password');
    }
    nm_login_clear();
    $issued = nm_token_issue();
    nm_ok(['token' => $issued['token'], 'expires_at' => nm_iso8601($issued['exp'])]);
}

function nm_api_whoami(array $in)
{
    $method = nm_auth_method();
    $expires = ($method === null) ? null : nm_auth_expires_at();
    if (session_status() === PHP_SESSION_ACTIVE) {
        session_write_close();
    }
    nm_ok([
        'authenticated' => $method !== null,
        'via' => $method,
        'expires_at' => $expires === null ? null : nm_iso8601($expires),
    ]);
}

// ---------------------------------------------------------------------------
// Public reads
// ---------------------------------------------------------------------------

function nm_api_lists_meta(array $in)
{
    $manifest = nm_load_manifest();

    // count cache keyed by file md5 (so it can never be stale)
    $cache = [];
    if (is_file(NM_META_CACHE_FILE)) {
        $decoded = json_decode((string) @file_get_contents(NM_META_CACHE_FILE), true);
        if (is_array($decoded)) {
            $cache = $decoded;
        }
    }
    $newCache = [];

    $out = [];
    foreach ($manifest as $entry) {
        $item = nm_list_public_entry($entry);
        $item['count'] = 0;
        $item['mtime'] = null;
        $item['bytes'] = 0;
        $item['etag'] = null;
        $path = nm_list_path($entry['slug']);
        if (nm_valid_slug($entry['slug']) && is_file($path)) {
            clearstatcache(true, $path);
            $etag = md5_file($path);
            $item['mtime'] = (int) filemtime($path);
            $item['bytes'] = (int) filesize($path);
            $item['etag'] = ($etag !== false) ? $etag : ($item['mtime'] . '-' . $item['bytes']);
            if (isset($cache[$item['etag']]) && is_int($cache[$item['etag']])) {
                $count = $cache[$item['etag']];
            } else {
                $data = nm_read_list_file($path, false);
                $count = is_array($data) ? count($data) : 0;
                unset($data);
            }
            $newCache[$item['etag']] = $count;
            $item['count'] = $count;
        }
        $out[] = $item;
    }

    if ($newCache != $cache) {
        $tmp = NM_META_CACHE_FILE . '.tmp-' . bin2hex(random_bytes(4));
        if (@file_put_contents($tmp, json_encode(empty($newCache) ? new stdClass() : $newCache)) !== false) {
            if (!@rename($tmp, NM_META_CACHE_FILE)) {
                @unlink($tmp);
            }
        }
    }

    nm_ok(['lists' => $out]);
}

function nm_api_movie(array $in)
{
    $id = nm_in_movie_id($in);
    $found = nm_find_film($id);
    if (empty($found['lists'])) {
        nm_fail(404, 'Movie not in any list');
    }
    nm_ok([
        'movie' => $found['first'],
        'lists' => $found['lists'],
        'rating' => $found['rating'],
        'screenshots' => $found['screenshots'],
    ]);
}

function nm_api_thumb(array $in)
{
    $path = nm_in_str($in, 'path', '');
    if (nm_screenshot_abs_path($path) === null) {
        nm_fail(400, 'Invalid screenshot path');
    }
    $file = nm_screenshot_existing_file($path);
    if ($file === null) {
        nm_fail(404, 'Screenshot not found');
    }
    $w = (isset($in['w']) && is_numeric($in['w'])) ? (int) $in['w'] : 600;
    $w = max(NM_THUMB_MIN_W, min(NM_THUMB_MAX_W, $w));

    $cache = nm_thumb_cache_path($path, $w);
    if (is_file($cache) && filemtime($cache) >= filemtime($file)) {
        nm_send_jpeg_file($cache);
    }

    if (!function_exists('imagecreatetruecolor') || !function_exists('imagejpeg') || !function_exists('imagecopyresampled')) {
        nm_thumb_redirect($path);
    }
    $info = @getimagesize($file);
    if ($info === false) {
        nm_thumb_redirect($path);
    }
    $srcW = (int) $info[0];
    $srcH = (int) $info[1];
    $type = (int) $info[2];
    if ($srcW <= 0 || $srcH <= 0 || $srcW * $srcH > 50000000) {
        nm_thumb_redirect($path);
    }
    nm_raise_memory_limit(384);

    $src = false;
    if ($type === IMAGETYPE_JPEG && function_exists('imagecreatefromjpeg')) {
        $src = @imagecreatefromjpeg($file);
    } elseif ($type === IMAGETYPE_PNG && function_exists('imagecreatefrompng')) {
        $src = @imagecreatefrompng($file);
    } elseif (defined('IMAGETYPE_WEBP') && $type === IMAGETYPE_WEBP && function_exists('imagecreatefromwebp')) {
        $src = @imagecreatefromwebp($file);
    } elseif ($type === IMAGETYPE_GIF && function_exists('imagecreatefromgif')) {
        $src = @imagecreatefromgif($file);
    }
    if (!$src) {
        nm_thumb_redirect($path);
    }

    // iPhone JPEGs carry their rotation in EXIF; GD ignores it.
    if ($type === IMAGETYPE_JPEG && function_exists('exif_read_data') && function_exists('imagerotate')) {
        $exif = @exif_read_data($file);
        $orientation = (is_array($exif) && isset($exif['Orientation'])) ? (int) $exif['Orientation'] : 1;
        $rotated = false;
        if ($orientation === 3) {
            $rotated = imagerotate($src, 180, 0);
        } elseif ($orientation === 6) {
            $rotated = imagerotate($src, -90, 0);
        } elseif ($orientation === 8) {
            $rotated = imagerotate($src, 90, 0);
        }
        if ($rotated) {
            imagedestroy($src);
            $src = $rotated;
        }
    }

    $sw = imagesx($src);
    $sh = imagesy($src);
    $tw = min($w, $sw);
    $th = max(1, (int) round($sh * $tw / $sw));
    $dst = imagecreatetruecolor($tw, $th);
    $white = imagecolorallocate($dst, 255, 255, 255);
    imagefilledrectangle($dst, 0, 0, $tw, $th, $white);
    imagecopyresampled($dst, $src, 0, 0, 0, 0, $tw, $th, $sw, $sh);
    imagedestroy($src);

    if (!is_dir(NM_THUMBS_DIR)) {
        @mkdir(NM_THUMBS_DIR, 0755, true);
    }
    if (is_dir(NM_THUMBS_DIR)) {
        $tmp = $cache . '.tmp-' . bin2hex(random_bytes(4));
        if (@imagejpeg($dst, $tmp, 80) && @rename($tmp, $cache)) {
            imagedestroy($dst);
            nm_send_jpeg_file($cache);
        }
        @unlink($tmp);
    }

    // Cache folder not writable: stream the thumbnail directly.
    header('Content-Type: image/jpeg');
    header('Cache-Control: public, max-age=31536000');
    imagejpeg($dst, null, 80);
    imagedestroy($dst);
    exit;
}

function nm_send_jpeg_file($file)
{
    header('Content-Type: image/jpeg');
    header('Cache-Control: public, max-age=31536000');
    header('Content-Length: ' . filesize($file));
    if (!isset($_SERVER['REQUEST_METHOD']) || strtoupper((string) $_SERVER['REQUEST_METHOD']) !== 'HEAD') {
        readfile($file);
    }
    exit;
}

function nm_thumb_redirect($path)
{
    header('Location: ../' . $path, true, 302);
    exit;
}

function nm_raise_memory_limit($megabytes)
{
    $current = (string) ini_get('memory_limit');
    if ($current === '-1') {
        return;
    }
    $value = (int) $current;
    $unit = strtolower(substr(trim($current), -1));
    if ($unit === 'g') {
        $value *= 1024;
    } elseif ($unit === 'k') {
        $value = (int) ($value / 1024);
    } elseif ($unit !== 'm') {
        $value = (int) ($value / 1048576);
    }
    if ($value < $megabytes) {
        @ini_set('memory_limit', $megabytes . 'M');
    }
}

// ---------------------------------------------------------------------------
// TMDB (admin)
// ---------------------------------------------------------------------------

function nm_api_tmdb_search(array $in)
{
    $query = nm_in_str($in, 'query', '');
    if ($query === '') {
        nm_fail(400, 'Missing query');
    }
    $language = nm_in_language($in, 'en-US');
    $res = nm_tmdb_get('/search/movie', [
        'query' => $query,
        'language' => $language,
        'page' => 1,
        'include_adult' => 'false',
    ]);
    if ($res['status'] !== 200 || !is_array($res['data']) || !isset($res['data']['results']) || !is_array($res['data']['results'])) {
        nm_fail(502, 'TMDB request failed');
    }
    $results = [];
    foreach (array_slice($res['data']['results'], 0, 20) as $m) {
        if (!is_array($m) || !isset($m['id'])) {
            continue;
        }
        $releaseDate = (isset($m['release_date']) && is_string($m['release_date'])) ? $m['release_date'] : '';
        $title = isset($m['title']) ? (string) $m['title'] : '';
        $results[] = [
            'id' => (int) $m['id'],
            'title' => $title,
            'original_title' => isset($m['original_title']) ? (string) $m['original_title'] : $title,
            'year' => preg_match('/^\d{4}/', $releaseDate) ? (int) substr($releaseDate, 0, 4) : null,
            'release_date' => $releaseDate !== '' ? $releaseDate : null,
            'poster_path' => isset($m['poster_path']) ? $m['poster_path'] : null,
            'overview' => isset($m['overview']) ? (string) $m['overview'] : '',
        ];
    }
    nm_ok(['results' => $results]);
}

function nm_api_tmdb_movie(array $in)
{
    $id = nm_in_movie_id($in);
    $language = nm_in_language($in, null);
    $status = 0;
    $movie = nm_fetch_movie($id, $language, $status);
    if ($movie === null) {
        nm_tmdb_failure($status);
    }
    nm_ok(['movie' => $movie]);
}

function nm_api_resolve(array $in)
{
    $query = nm_in_str($in, 'query', '');
    if ($query === '') {
        nm_fail(400, 'Missing query');
    }
    $m = [];
    if (preg_match('/^tmdb:\s*(\d+)$/i', $query, $m)
        || preg_match('/^(\d+)$/', $query, $m)
        || preg_match('~themoviedb\.org/movie/(\d+)~i', $query, $m)) {
        $id = (int) $m[1];
        if ($id > 0) {
            nm_ok(['tmdb_id' => $id]);
        }
    }
    if (preg_match('/tt\d+/', $query, $m)) {
        $res = nm_tmdb_get('/find/' . $m[0], ['external_source' => 'imdb_id']);
        if ($res['status'] !== 200 || !is_array($res['data'])) {
            nm_fail(502, 'TMDB request failed');
        }
        if (!empty($res['data']['movie_results'][0]['id'])) {
            nm_ok(['tmdb_id' => (int) $res['data']['movie_results'][0]['id']]);
        }
    }
    nm_fail(404, 'Could not resolve a TMDB movie id');
}

/**
 * TMDB /movie/now_playing for one region (default IT), up to 3 pages, with genre names instead of ids.
 * Kept 12 hours in admin/.nowmovies-now-playing-<region>-<language>.json (the app keeps its own copy as long).
 */
function nm_api_tmdb_now_playing(array $in)
{
    $region = strtoupper(nm_in_str($in, 'region', 'IT'));
    if (!preg_match('/^[A-Z]{2}$/', $region)) {
        nm_fail(400, 'Invalid region (use e.g. IT)');
    }
    $language = nm_in_language($in, 'en-US');
    $pages = (isset($in['pages']) && is_numeric($in['pages'])) ? max(1, min(3, (int) $in['pages'])) : 3;

    $cacheFile = __DIR__ . '/.nowmovies-now-playing-' . $region . '-' . $language . '-' . $pages . '.json';
    if (is_file($cacheFile) && (time() - (int) filemtime($cacheFile)) < 43200) {
        $cached = json_decode((string) @file_get_contents($cacheFile), true);
        if (is_array($cached) && isset($cached['results']) && is_array($cached['results'])) {
            nm_ok($cached);
        }
    }

    $genres = [];
    $g = nm_tmdb_get('/genre/movie/list', ['language' => $language]);
    if ($g['status'] === 200 && is_array($g['data']) && isset($g['data']['genres']) && is_array($g['data']['genres'])) {
        foreach ($g['data']['genres'] as $genre) {
            if (is_array($genre) && isset($genre['id'], $genre['name'])) {
                $genres[(int) $genre['id']] = (string) $genre['name'];
            }
        }
    }

    $results = [];
    $seen = [];
    $dates = null;
    for ($page = 1; $page <= $pages; $page++) {
        $res = nm_tmdb_get('/movie/now_playing', ['region' => $region, 'language' => $language, 'page' => $page]);
        if ($res['status'] !== 200 || !is_array($res['data']) || !isset($res['data']['results']) || !is_array($res['data']['results'])) {
            if ($page === 1) {
                nm_tmdb_failure($res['status']);
            }
            break;
        }
        if ($dates === null && isset($res['data']['dates']) && is_array($res['data']['dates'])) {
            $dates = [
                'minimum' => isset($res['data']['dates']['minimum']) ? (string) $res['data']['dates']['minimum'] : null,
                'maximum' => isset($res['data']['dates']['maximum']) ? (string) $res['data']['dates']['maximum'] : null,
            ];
        }
        foreach ($res['data']['results'] as $m) {
            if (!is_array($m) || !isset($m['id']) || !empty($m['adult'])) {
                continue;
            }
            $id = (int) $m['id'];
            if ($id <= 0 || isset($seen[$id])) {
                continue;
            }
            $seen[$id] = true;
            $names = [];
            foreach ((isset($m['genre_ids']) && is_array($m['genre_ids'])) ? $m['genre_ids'] : [] as $gid) {
                if (isset($genres[(int) $gid])) {
                    $names[] = $genres[(int) $gid];
                }
            }
            $title = isset($m['title']) ? (string) $m['title'] : '';
            $releaseDate = (isset($m['release_date']) && is_string($m['release_date']) && $m['release_date'] !== '') ? $m['release_date'] : null;
            $results[] = [
                'id' => $id,
                'title' => $title,
                'original_title' => isset($m['original_title']) ? (string) $m['original_title'] : $title,
                'release_date' => $releaseDate,
                'poster_path' => isset($m['poster_path']) ? $m['poster_path'] : null,
                'backdrop_path' => isset($m['backdrop_path']) ? $m['backdrop_path'] : null,
                'overview' => isset($m['overview']) ? (string) $m['overview'] : '',
                'genres' => $names,
                'popularity' => isset($m['popularity']) ? (float) $m['popularity'] : null,
            ];
        }
        $total = isset($res['data']['total_pages']) ? (int) $res['data']['total_pages'] : 1;
        if ($page >= $total) {
            break;
        }
    }

    $out = ['region' => $region, 'language' => $language, 'dates' => $dates, 'results' => $results];
    $tmp = $cacheFile . '.tmp-' . bin2hex(random_bytes(4));
    if (@file_put_contents($tmp, json_encode($out, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE)) !== false) {
        if (!@rename($tmp, $cacheFile)) {
            @unlink($tmp);
        }
    }
    nm_ok($out);
}

// ---------------------------------------------------------------------------
// Film writes
// ---------------------------------------------------------------------------

/**
 * Shared body of "add" and "move". Must run inside the write lock.
 * Writes the film into $to (creating the list if needed), optionally removes it from $from,
 * syncs rating + screenshots into every other list containing it, and adds $to to the
 * manifest if missing. $fresh is the TMDB record (null when TMDB failed).
 */
function nm_api_place_film($tmdbId, $to, $from, $fresh, $freshStatus, $ratingGiven, $ratingValue, $addedDate)
{
    $manifest = nm_load_manifest();
    $scan = nm_manifest_slugs($manifest);
    foreach ([$to, $from] as $extra) {
        if ($extra !== null && !in_array($extra, $scan, true)) {
            $scan[] = $extra;
        }
    }

    $records = [];
    foreach ($scan as $slug) {
        $list = nm_load_list($slug);
        if (isset($list[$tmdbId]) && is_array($list[$tmdbId])) {
            $records[$slug] = $list[$tmdbId];
        }
        unset($list);
    }
    $inTo = isset($records[$to]);
    $inFrom = ($from !== null) && isset($records[$from]);

    // Replay of a move that already happened.
    if ($from !== null && !$inFrom && $inTo) {
        return ['movie' => $records[$to], 'lists_updated' => []];
    }

    if ($fresh !== null) {
        $movie = $fresh;
    } else {
        $fallback = null;
        if ($inFrom) {
            $fallback = $records[$from];
        } elseif ($inTo) {
            $fallback = $records[$to];
        } elseif (!empty($records)) {
            $fallback = reset($records);
        }
        if ($fallback === null) {
            nm_tmdb_failure($freshStatus);
        }
        $movie = $fallback;
    }
    unset($movie['your-rating'], $movie['added_date'], $movie['screenshots']);

    // Rating: given > this list > any other list.
    if ($ratingGiven) {
        $rating = $ratingValue;
    } else {
        $rating = null;
        if ($inTo && isset($records[$to]['your-rating'])) {
            $rating = nm_normalize_rating($records[$to]['your-rating']);
        }
        if ($rating === null) {
            foreach ($records as $rec) {
                if (isset($rec['your-rating'])) {
                    $candidate = nm_normalize_rating($rec['your-rating']);
                    if ($candidate !== null) {
                        $rating = $candidate;
                        break;
                    }
                }
            }
        }
    }
    if ($rating !== null) {
        $movie['your-rating'] = $rating;
    }

    // Screenshots: union from every list.
    $shots = [];
    foreach ($records as $rec) {
        if (isset($rec['screenshots']) && is_array($rec['screenshots'])) {
            $shots = nm_union($shots, $rec['screenshots']);
        }
    }
    if (!empty($shots)) {
        $movie['screenshots'] = $shots;
    }

    // added_date: given > existing in this list > today when new to the list.
    if ($addedDate !== null) {
        $movie['added_date'] = $addedDate;
    } elseif ($inTo) {
        if (isset($records[$to]['added_date'])) {
            $movie['added_date'] = $records[$to]['added_date'];
        }
    } else {
        $movie['added_date'] = date('Y-m-d');
    }

    $updated = [];

    // Write the destination first: a crash between the two writes leaves the film in
    // both lists, never in none.
    $toList = nm_load_list($to);
    $toList[$tmdbId] = $movie;
    nm_save_list($to, $toList);
    unset($toList);
    $updated[] = $to;

    if ($inFrom) {
        $fromList = nm_load_list($from);
        unset($fromList[$tmdbId]);
        nm_save_list($from, $fromList);
        unset($fromList);
        $updated[] = $from;
    }

    foreach (array_keys($records) as $slug) {
        if ($slug === $to || $slug === $from) {
            continue;
        }
        $list = nm_load_list($slug);
        if (!isset($list[$tmdbId]) || !is_array($list[$tmdbId])) {
            continue;
        }
        $rec = $list[$tmdbId];
        $before = $rec;
        if ($rating !== null) {
            $rec['your-rating'] = $rating;
        } elseif ($ratingGiven) {
            unset($rec['your-rating']);
        }
        if (!empty($shots)) {
            $rec['screenshots'] = $shots;
        }
        if ($rec !== $before) {
            $list[$tmdbId] = $rec;
            nm_save_list($slug, $list);
            $updated[] = $slug;
        }
        unset($list);
    }

    if (nm_manifest_index($manifest, $to) < 0) {
        $manifest[] = ['slug' => $to, 'description' => '', 'color' => NM_DEFAULT_COLOR];
        nm_save_manifest($manifest);
    }

    return ['movie' => $movie, 'lists_updated' => $updated];
}

function nm_api_add(array $in)
{
    $slug = nm_in_slug($in, 'list');
    $id = nm_in_id($in, 'tmdb_id');
    $rating = nm_in_rating($in, 'rating');
    $date = nm_in_date($in, 'added_date');

    $status = 0;
    $fresh = nm_fetch_movie($id, null, $status); // network call outside the lock

    $result = nm_with_lock(function () use ($id, $slug, $fresh, $status, $rating, $date) {
        return nm_api_place_film($id, $slug, null, $fresh, $status, $rating[0], $rating[1], $date);
    });
    nm_ok(['movie' => $result['movie'], 'lists_updated' => $result['lists_updated']]);
}

function nm_api_move(array $in)
{
    $id = nm_in_id($in, 'tmdb_id');
    $from = nm_in_slug($in, 'from');
    $to = nm_in_slug($in, 'to');
    if ($from === $to) {
        nm_fail(400, 'from and to must be different lists');
    }
    $rating = nm_in_rating($in, 'rating');
    $date = nm_in_date($in, 'added_date');

    $status = 0;
    $fresh = nm_fetch_movie($id, null, $status);

    $result = nm_with_lock(function () use ($id, $from, $to, $fresh, $status, $rating, $date) {
        return nm_api_place_film($id, $to, $from, $fresh, $status, $rating[0], $rating[1], $date);
    });
    nm_ok(['movie' => $result['movie'], 'lists_updated' => $result['lists_updated']]);
}

function nm_api_remove(array $in)
{
    $slug = nm_in_slug($in, 'list');
    $id = nm_in_id($in, 'tmdb_id');
    $removed = nm_with_lock(function () use ($slug, $id) {
        if (!is_file(nm_list_path($slug))) {
            return false;
        }
        $list = nm_load_list($slug);
        if (!isset($list[$id])) {
            return false;
        }
        unset($list[$id]);
        nm_save_list($slug, $list);
        return true;
    });
    nm_ok(['removed' => $removed]);
}

function nm_api_remove_everywhere(array $in)
{
    $id = nm_in_id($in, 'tmdb_id');
    $deleteShots = nm_in_bool($in, 'delete_screenshots', false);
    $result = nm_with_lock(function () use ($id, $deleteShots) {
        $removedFrom = [];
        $shots = [];
        foreach (nm_manifest_slugs(nm_load_manifest()) as $slug) {
            $list = nm_load_list($slug);
            if (!isset($list[$id])) {
                continue;
            }
            if (is_array($list[$id]) && isset($list[$id]['screenshots']) && is_array($list[$id]['screenshots'])) {
                $shots = nm_union($shots, $list[$id]['screenshots']);
            }
            unset($list[$id]);
            nm_save_list($slug, $list);
            $removedFrom[] = $slug;
            unset($list);
        }
        $deleted = [];
        if ($deleteShots) {
            foreach ($shots as $path) {
                if (nm_delete_screenshot_file($path)) {
                    $deleted[] = $path;
                }
            }
        }
        return ['lists' => $removedFrom, 'deleted_screenshots' => $deleted];
    });
    nm_ok($result);
}

function nm_api_set_rating(array $in)
{
    $id = nm_in_id($in, 'tmdb_id');
    if (!array_key_exists('rating', $in)) {
        nm_fail(400, 'Missing rating (send null to clear it)');
    }
    $parsed = nm_in_rating($in, 'rating');
    $rating = $parsed[1];

    $lists = nm_with_lock(function () use ($id, $rating) {
        $found = [];
        foreach (nm_manifest_slugs(nm_load_manifest()) as $slug) {
            $list = nm_load_list($slug);
            if (!isset($list[$id]) || !is_array($list[$id])) {
                continue;
            }
            $found[] = $slug;
            $before = $list[$id];
            if ($rating === null) {
                unset($list[$id]['your-rating']);
            } else {
                $list[$id]['your-rating'] = $rating;
            }
            if ($list[$id] !== $before) {
                nm_save_list($slug, $list);
            }
            unset($list);
        }
        return $found;
    });
    if (empty($lists)) {
        nm_fail(404, 'Movie not in any list');
    }
    nm_ok(['rating' => $rating, 'lists_updated' => $lists]);
}

function nm_api_set_added_date(array $in)
{
    $slug = nm_in_slug($in, 'list');
    $id = nm_in_id($in, 'tmdb_id');
    if (!array_key_exists('date', $in)) {
        nm_fail(400, 'Missing date (send null to clear it)');
    }
    $date = nm_in_date($in, 'date');

    $found = nm_with_lock(function () use ($slug, $id, $date) {
        if (!is_file(nm_list_path($slug))) {
            return false;
        }
        $list = nm_load_list($slug);
        if (!isset($list[$id]) || !is_array($list[$id])) {
            return false;
        }
        $before = $list[$id];
        if ($date === null) {
            unset($list[$id]['added_date']);
        } else {
            $list[$id]['added_date'] = $date;
        }
        if ($list[$id] !== $before) {
            nm_save_list($slug, $list);
        }
        return true;
    });
    if (!$found) {
        nm_fail(404, 'Movie not in list');
    }
    nm_ok(['added_date' => $date]);
}

// ---------------------------------------------------------------------------
// Screenshots
// ---------------------------------------------------------------------------

function nm_api_upload_screenshots(array $in)
{
    $id = nm_in_id($in, 'tmdb_id');
    $files = nm_collect_uploads('screenshots');
    if (empty($files)) {
        nm_fail(400, 'No files uploaded (use the field screenshots[])');
    }
    foreach ($files as $f) {
        if ($f['error'] === UPLOAD_ERR_INI_SIZE || $f['error'] === UPLOAD_ERR_FORM_SIZE) {
            nm_fail(400, 'File too large for the server: ' . $f['name']);
        }
        if ($f['error'] !== UPLOAD_ERR_OK || !is_uploaded_file($f['tmp_name'])) {
            nm_fail(400, 'Upload failed: ' . $f['name']);
        }
        if ($f['size'] > 25 * 1024 * 1024) {
            nm_fail(400, 'File too large (max 25 MB): ' . $f['name']);
        }
        if (!nm_is_allowed_image($f['tmp_name'], $f['name'])) {
            nm_fail(400, 'Not an accepted image (jpg, png, heic, webp): ' . $f['name']);
        }
    }

    $result = nm_with_lock(function () use ($id, $files) {
        $found = nm_find_film($id);
        if (empty($found['lists'])) {
            nm_fail(404, 'Movie not in any list');
        }
        $dirRel = 'screenshots/' . $id;
        $dirAbs = NM_ROOT . '/' . $dirRel;
        if (!is_dir($dirAbs) && !@mkdir($dirAbs, 0755, true)) {
            nm_fail(500, 'Cannot create the screenshot folder');
        }
        $uploaded = [];
        foreach ($files as $f) {
            $existing = nm_find_duplicate_file($dirAbs, $f['tmp_name']);
            if ($existing !== null) {
                $uploaded[] = $dirRel . '/' . $existing;
                continue;
            }
            $finalName = uniqid() . '_' . nm_safe_upload_name($f['name']);
            if (!move_uploaded_file($f['tmp_name'], $dirAbs . '/' . $finalName)) {
                nm_fail(500, 'Cannot save ' . $f['name']);
            }
            @chmod($dirAbs . '/' . $finalName, 0644);
            $uploaded[] = $dirRel . '/' . $finalName;
        }
        $union = nm_union($found['screenshots'], $uploaded);
        foreach ($found['lists'] as $slug) {
            $list = nm_load_list($slug);
            if (!isset($list[$id]) || !is_array($list[$id])) {
                continue;
            }
            $list[$id]['screenshots'] = $union;
            nm_save_list($slug, $list);
            unset($list);
        }
        return ['uploaded' => $uploaded, 'screenshots' => $union];
    });
    nm_ok($result);
}

function nm_api_delete_screenshot(array $in)
{
    $id = nm_in_id($in, 'tmdb_id');
    $path = nm_in_str($in, 'path', '');
    if (nm_screenshot_abs_path($path) === null) {
        nm_fail(400, 'Invalid screenshot path');
    }

    $remaining = nm_with_lock(function () use ($id, $path) {
        $referenced = false;
        $remaining = [];
        foreach (nm_manifest_slugs(nm_load_manifest()) as $slug) {
            $list = nm_load_list($slug);
            if (!isset($list[$id]) || !is_array($list[$id])) {
                continue;
            }
            $shots = (isset($list[$id]['screenshots']) && is_array($list[$id]['screenshots'])) ? $list[$id]['screenshots'] : [];
            if (in_array($path, $shots, true)) {
                $referenced = true;
                $shots = array_values(array_filter($shots, function ($s) use ($path) {
                    return $s !== $path;
                }));
                $list[$id]['screenshots'] = $shots;
                nm_save_list($slug, $list);
            }
            $remaining = nm_union($remaining, $shots);
            unset($list);
        }
        // Only delete files that belong to this film.
        if ($referenced || nm_screenshot_film_id($path) === $id) {
            nm_delete_screenshot_file($path);
        }
        return $remaining;
    });
    nm_ok(['remaining' => $remaining]);
}

// ---------------------------------------------------------------------------
// Lists
// ---------------------------------------------------------------------------

function nm_api_create_list(array $in)
{
    $name = nm_in_str($in, 'name', '');
    $slugParam = nm_in_str($in, 'slug', '');
    $slug = ($slugParam !== '') ? nm_sanitize_slug($slugParam) : nm_slug_from_name($name);
    if (!nm_valid_slug($slug)) {
        nm_fail(400, 'Missing or invalid list name/slug');
    }
    $color = nm_in_color($in, 'color');
    $description = nm_in_str($in, 'description', '');

    $result = nm_with_lock(function () use ($slug, $name, $color, $description) {
        $manifest = nm_load_manifest();
        $idx = nm_manifest_index($manifest, $slug);
        $fileExisted = is_file(nm_list_path($slug));
        $entryExisted = $idx >= 0;
        if (!$fileExisted) {
            nm_save_list($slug, []);
        }
        if (!$entryExisted) {
            $manifest[] = [
                'slug' => $slug,
                'name' => ($name !== '') ? $name : null,
                'description' => $description,
                'color' => ($color !== null) ? $color : nm_random_list_color(),
                'protected' => false,
            ];
            nm_save_manifest($manifest);
            $manifest = nm_load_manifest();
            $idx = nm_manifest_index($manifest, $slug);
        }
        return ['existed' => $fileExisted || $entryExisted, 'list' => nm_list_public_entry($manifest[$idx])];
    });
    nm_ok($result);
}

function nm_api_update_list(array $in)
{
    $slug = nm_in_slug($in, 'slug');
    $hasName = array_key_exists('name', $in);
    $name = nm_in_str($in, 'name', '');
    $color = nm_in_color($in, 'color');
    $hasDescription = array_key_exists('description', $in);
    $description = nm_in_str($in, 'description', '');

    $entry = nm_with_lock(function () use ($slug, $hasName, $name, $color, $hasDescription, $description) {
        $manifest = nm_load_manifest();
        $idx = nm_manifest_index($manifest, $slug);
        if ($idx < 0) {
            return null;
        }
        $before = $manifest[$idx];
        if ($hasName) {
            $manifest[$idx]['name'] = ($name === '') ? null : $name;
        }
        if ($color !== null) {
            $manifest[$idx]['color'] = $color;
        }
        if ($hasDescription) {
            $manifest[$idx]['description'] = $description;
        }
        if ($manifest[$idx] !== $before) {
            nm_save_manifest($manifest);
        }
        return nm_list_public_entry($manifest[$idx]);
    });
    if ($entry === null) {
        nm_fail(404, 'List not found');
    }
    nm_ok(['list' => $entry]);
}

function nm_api_delete_list(array $in)
{
    $slug = nm_in_slug($in, 'slug');
    if (in_array($slug, ['favourites', 'watchlist'], true)) {
        nm_fail(409, 'This list cannot be deleted');
    }
    $deleted = nm_with_lock(function () use ($slug) {
        $manifest = nm_load_manifest();
        $idx = nm_manifest_index($manifest, $slug);
        if ($idx >= 0 && $manifest[$idx]['protected']) {
            nm_fail(409, 'This list cannot be deleted');
        }
        $path = nm_list_path($slug);
        $fileExists = is_file($path);
        if ($idx < 0 && !$fileExists) {
            return false;
        }
        if ($fileExists) {
            nm_retire_file($path); // kept as liste/<slug>.json.bak
        }
        if ($idx >= 0) {
            array_splice($manifest, $idx, 1);
            nm_save_manifest($manifest);
        }
        return true;
    });
    nm_ok(['deleted' => $deleted]);
}

function nm_api_reorder_lists(array $in)
{
    $slugs = isset($in['slugs']) ? $in['slugs'] : null;
    if (is_string($slugs)) {
        $slugs = preg_split('/[\s,]+/', $slugs, -1, PREG_SPLIT_NO_EMPTY);
    }
    if (!is_array($slugs)) {
        nm_fail(400, 'Missing slugs (array)');
    }
    $wanted = [];
    foreach ($slugs as $s) {
        $clean = nm_sanitize_slug($s);
        if ($clean !== '' && !in_array($clean, $wanted, true)) {
            $wanted[] = $clean;
        }
    }

    $order = nm_with_lock(function () use ($wanted) {
        $manifest = nm_load_manifest();
        $bySlug = [];
        foreach ($manifest as $entry) {
            $bySlug[$entry['slug']] = $entry;
        }
        $new = [];
        $placed = [];
        foreach ($wanted as $slug) {
            if (isset($bySlug[$slug]) && !isset($placed[$slug])) {
                $new[] = $bySlug[$slug];
                $placed[$slug] = true;
            }
        }
        foreach ($manifest as $entry) {
            if (!isset($placed[$entry['slug']])) {
                $new[] = $entry;
                $placed[$entry['slug']] = true;
            }
        }
        if ($new !== $manifest) {
            nm_save_manifest($new);
        }
        $out = [];
        foreach ($new as $entry) {
            $out[] = $entry['slug'];
        }
        return $out;
    });
    nm_ok(['order' => $order]);
}

function nm_api_refresh_metadata(array $in)
{
    $language = nm_in_language($in, null);
    $ids = [];
    $nextOffset = null;
    $total = 0;

    if (isset($in['tmdb_ids'])) {
        $raw = $in['tmdb_ids'];
        if (is_string($raw)) {
            $raw = preg_split('/[\s,]+/', $raw, -1, PREG_SPLIT_NO_EMPTY);
        }
        if (!is_array($raw)) {
            nm_fail(400, 'Invalid tmdb_ids');
        }
        foreach ($raw as $value) {
            $id = nm_parse_id($value, 'tmdb_ids');
            if (!in_array($id, $ids, true)) {
                $ids[] = $id;
            }
        }
        if (count($ids) > 50) {
            nm_fail(400, 'At most 50 tmdb_ids per call');
        }
        $total = count($ids);
    } elseif (isset($in['list'])) {
        $slug = nm_in_slug($in, 'list');
        if (!is_file(nm_list_path($slug))) {
            nm_fail(404, 'List not found');
        }
        $all = [];
        foreach (array_keys(nm_load_list($slug)) as $key) {
            if ((int) $key > 0) {
                $all[] = (int) $key;
            }
        }
        $total = count($all);
        $offset = (isset($in['offset']) && is_numeric($in['offset'])) ? max(0, (int) $in['offset']) : 0;
        $ids = array_slice($all, $offset, 50);
        $nextOffset = ($offset + 50 < $total) ? $offset + 50 : null;
    } else {
        nm_fail(400, 'Missing tmdb_ids or list');
    }

    @set_time_limit(300);
    $fresh = [];
    $failed = [];
    foreach ($ids as $id) {
        $movie = nm_fetch_movie($id, $language);
        if ($movie === null) {
            $failed[] = $id;
        } else {
            $fresh[$id] = $movie;
        }
    }

    $refreshedIds = nm_with_lock(function () use ($fresh) {
        $done = [];
        if (empty($fresh)) {
            return $done;
        }
        foreach (nm_manifest_slugs(nm_load_manifest()) as $slug) {
            $list = nm_load_list($slug);
            $changed = false;
            foreach ($fresh as $id => $movie) {
                if (!isset($list[$id]) || !is_array($list[$id])) {
                    continue;
                }
                $old = $list[$id];
                $new = $movie;
                foreach (['your-rating', 'added_date', 'screenshots'] as $appField) {
                    unset($new[$appField]);
                    if (array_key_exists($appField, $old)) {
                        $new[$appField] = $old[$appField];
                    }
                }
                $list[$id] = $new;
                $changed = true;
                $done[$id] = true;
            }
            if ($changed) {
                nm_save_list($slug, $list);
            }
            unset($list);
        }
        return array_keys($done);
    });

    foreach (array_keys($fresh) as $id) {
        if (!in_array($id, $refreshedIds, true)) {
            $failed[] = $id; // not in any list
        }
    }

    nm_ok([
        'refreshed' => count($refreshedIds),
        'failed' => $failed,
        'total' => $total,
        'next_offset' => $nextOffset,
    ]);
}

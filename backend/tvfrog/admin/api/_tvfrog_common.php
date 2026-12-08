<?php
// Shared by data_handler.php, ops.php and auth.php (TVfrog standard edition, nowfrog bridge).
// Not an endpoint: admin/api/.htaccess denies direct requests to files starting with "_".
//
// The data file is decoded as PHP objects (never assoc arrays) so that empty JSON objects stay {} and ids keep
// their JSON type (TVMaze ids are numbers, anime ids are strings): the web app depends on both.

if (!defined('TVF_API_DIR')) define('TVF_API_DIR', __DIR__);
if (!defined('TVF_DATA_DIR')) define('TVF_DATA_DIR', __DIR__ . '/../../data');
define('TVF_TOKEN_FILE', TVF_API_DIR . '/.auth_tokens');
define('TVF_DATA_FILE', TVF_DATA_DIR . '/app_data.json');
define('TVF_LOCK_FILE', TVF_DATA_DIR . '/.app_data.lock');
define('TVF_BACKUP_DIR', TVF_DATA_DIR . '/backups');
define('TVF_OPS_SEEN_FILE', TVF_DATA_DIR . '/ops_seen.json');
define('TVF_BACKUPS_KEPT', 30);
define('TVF_OPS_SEEN_KEPT', 2000);
define('TVF_SHOW_ID_RE', '/^(?:(?:mal|kitsu|al)-)?\d{1,10}$/');
define('TVF_EP_KEY_RE', '/^\d{1,4}-\d{1,5}$/');
define('TVF_PROTECTED_LISTS', ['Favourites', 'Watchlist', 'Seen']);

function tvf_json($code, $payload) {
    http_response_code($code);
    header('Content-Type: application/json');
    echo json_encode($payload, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE);
    exit;
}

function tvf_fail($code, $message, $extra = []) {
    tvf_json($code, array_merge(['success' => false, 'message' => $message], $extra));
}

// Same check as the original scripts: the token's sha256 must be in .auth_tokens (entries may carry more fields).
function tvf_verify_token($token) {
    if (!$token || !is_string($token) || !file_exists(TVF_TOKEN_FILE)) return false;
    $tokens = json_decode(@file_get_contents(TVF_TOKEN_FILE), true);
    if (!is_array($tokens)) return false;
    $hash = hash('sha256', $token);
    foreach ($tokens as $t) {
        if (isset($t['token']) && is_string($t['token']) && hash_equals($t['token'], $hash)) return true;
    }
    return false;
}

function tvf_require_auth() {
    if (!tvf_verify_token($_SERVER['HTTP_X_AUTH_TOKEN'] ?? '')) tvf_fail(401, 'Unauthorized.');
}

function tvf_etag($raw) {
    return '"' . sha1($raw) . '"';
}

// Apache's mod_deflate may append "-gzip" to an ETag and proxies may weaken it ("W/"): compare the hash only.
function tvf_etag_matches($header, $etag) {
    $norm = function ($v) { return preg_replace('/^W\//', '', preg_replace('/-(gzip|br|deflate)"$/', '"', trim($v))); };
    foreach (explode(',', $header) as $candidate) {
        if ($norm($candidate) === $etag || trim($candidate) === '*') return true;
    }
    return false;
}

function tvf_default_raw() {
    return json_encode([
        'userLists' => new stdClass(),
        'followedShows' => [],
        'watchedEpisodes' => new stdClass(),
        'showData' => new stdClass(),
    ]);
}

function tvf_encode($data) {
    return json_encode($data, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE);
}

// Exclusive lock for every read-modify-write of app_data.json (ops.php, data_handler.php POST, migrations).
function tvf_lock() {
    if (!is_dir(TVF_DATA_DIR)) @mkdir(TVF_DATA_DIR, 0755, true);
    $h = fopen(TVF_LOCK_FILE, 'c');
    if (!$h || !flock($h, LOCK_EX)) tvf_fail(500, 'Cannot lock the data file.');
    return $h;
}

function tvf_unlock($h) {
    flock($h, LOCK_UN);
    fclose($h);
}

function tvf_read_raw() {
    if (!file_exists(TVF_DATA_FILE)) return null;
    $raw = file_get_contents(TVF_DATA_FILE);
    return $raw === false ? null : $raw;
}

// Before every write: today's copy (kept 30 days) and the previous version. Backups live in data/ (Deny from all).
function tvf_backup($raw) {
    if ($raw === null || $raw === '') return;
    if (!is_dir(TVF_BACKUP_DIR)) @mkdir(TVF_BACKUP_DIR, 0755, true);
    $daily = TVF_BACKUP_DIR . '/app_data-' . gmdate('Y-m-d') . '.json';
    if (!file_exists($daily)) @file_put_contents($daily, $raw);
    @file_put_contents(TVF_BACKUP_DIR . '/app_data-prev.json', $raw);
    $all = glob(TVF_BACKUP_DIR . '/app_data-????-??-??.json');
    if (is_array($all) && count($all) > TVF_BACKUPS_KEPT) {
        sort($all);
        foreach (array_slice($all, 0, count($all) - TVF_BACKUPS_KEPT) as $old) @unlink($old);
    }
}

// Writes a temporary file and renames it over the data file: a reader never sees half a file.
function tvf_write_raw($raw) {
    if (!is_dir(TVF_DATA_DIR)) @mkdir(TVF_DATA_DIR, 0755, true);
    $tmp = TVF_DATA_FILE . '.tmp-' . bin2hex(random_bytes(4));
    if (file_put_contents($tmp, $raw) === false) return false;
    if (!@rename($tmp, TVF_DATA_FILE)) {
        // Some hosts refuse rename over an existing file: fall back to a locked overwrite.
        $ok = file_put_contents(TVF_DATA_FILE, $raw, LOCK_EX) !== false;
        @unlink($tmp);
        return $ok;
    }
    return true;
}

function tvf_is_show_id($v) {
    if (is_int($v)) return $v >= 0;
    return is_string($v) && preg_match(TVF_SHOW_ID_RE, $v) === 1;
}

// The shape every client relies on. Returns an error message or null.
function tvf_validate_document($d) {
    if (!is_object($d)) return 'the data must be a JSON object';
    foreach (['userLists', 'followedShows', 'watchedEpisodes', 'showData'] as $k) {
        if (!property_exists($d, $k)) return "missing \"$k\"";
    }
    if (!is_object($d->userLists)) return '"userLists" must be an object';
    foreach ($d->userLists as $name => $ids) {
        if (!is_array($ids)) return "list \"$name\" must be an array";
        foreach ($ids as $id) if (!is_int($id) && !is_string($id)) return "list \"$name\" holds a bad id";
    }
    if (!is_array($d->followedShows)) return '"followedShows" must be an array';
    foreach ($d->followedShows as $id) if (!is_int($id) && !is_string($id)) return '"followedShows" holds a bad id';
    if (!is_object($d->watchedEpisodes)) return '"watchedEpisodes" must be an object';
    foreach ($d->watchedEpisodes as $show => $marks) {
        if (!is_object($marks) && !is_array($marks)) return "watched episodes of \"$show\" must be an object";
    }
    if (!is_object($d->showData)) return '"showData" must be an object';
    foreach ($d->showData as $show => $s) {
        if (!is_object($s)) return "show \"$show\" must be an object";
    }
    return null;
}

function tvf_count_marks($d) {
    $n = 0;
    if (isset($d->watchedEpisodes) && is_object($d->watchedEpisodes)) {
        foreach ($d->watchedEpisodes as $marks) $n += is_object($marks) ? count(get_object_vars($marks)) : (is_array($marks) ? count($marks) : 0);
    }
    return $n;
}

function tvf_count_shows($d) {
    return (isset($d->showData) && is_object($d->showData)) ? count(get_object_vars($d->showData)) : 0;
}

// A save that would drop more than half of the shows or of the watched episodes is a client that lost its data
// (the web app's "failed load, then save" bug), not something a person does. Returns an error message or null.
function tvf_shrink_check($old, $new) {
    if (!is_object($old)) return null;
    $checks = [['shows', tvf_count_shows($old), tvf_count_shows($new)], ['watched episodes', tvf_count_marks($old), tvf_count_marks($new)]];
    foreach ($checks as [$what, $before, $after]) {
        if ($before >= 10 && $after * 2 < $before) {
            return "Refused: this save would remove $what ($before → $after). Reload the app and try again.";
        }
    }
    return null;
}

function tvf_id_key($id) {
    return (string)$id;
}

function tvf_list_contains($list, $id) {
    foreach ($list as $x) if (tvf_id_key($x) === tvf_id_key($id)) return true;
    return false;
}

function tvf_list_without($list, $id) {
    return array_values(array_filter($list, function ($x) use ($id) { return tvf_id_key($x) !== tvf_id_key($id); }));
}

function tvf_marks_object(&$d, $key) {
    $marks = $d->watchedEpisodes->{$key} ?? null;
    if (is_array($marks)) {
        // Legacy format: ["1-1", ...] -> {"1-1": true}
        $o = new stdClass();
        foreach ($marks as $k) if (is_string($k)) $o->{$k} = true;
        $marks = $o;
    }
    if (!is_object($marks)) $marks = new stdClass();
    return $marks;
}

function tvf_is_orphan($d, $key) {
    foreach ($d->userLists as $ids) if (tvf_list_contains($ids, $key)) return false;
    if (tvf_list_contains($d->followedShows, $key)) return false;
    $marks = $d->watchedEpisodes->{$key} ?? null;
    if (is_object($marks) && count(get_object_vars($marks)) > 0) return false;
    if (is_array($marks) && count($marks) > 0) return false;
    return true;
}

// The watch time a client sends: an ISO-8601 timestamp (or a day). A time in the future (bad clock) becomes now.
function tvf_clean_at($at, $now) {
    if ($at === null) return true;
    if (!is_string($at) || strlen($at) > 40) return null;
    if (!preg_match('/^\d{4}-\d{2}-\d{2}(T\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:?\d{2}))?$/', $at)) return null;
    $t = strtotime($at);
    if ($t === false || $t < 946684800) return null;
    if ($t > $now + 300) return gmdate('Y-m-d\TH:i:s\Z', $now);
    return $at;
}

// Applies one operation (same rules as the app's TVOp.apply). Returns an error message or null; $d is changed in place.
function tvf_apply_op(&$d, $op, $now) {
    if (!is_object($op) || !isset($op->type) || !is_string($op->type)) return 'operation without a type';
    $type = $op->type;
    $needsShow = in_array($type, ['watch', 'unwatch', 'follow', 'unfollow', 'listAdd', 'listRemove', 'upsertShow', 'pruneShow'], true);
    $id = $op->showId ?? null;
    if ($needsShow && !tvf_is_show_id($id)) return "$type: bad show id";
    $key = $needsShow ? tvf_id_key($id) : '';
    $needsList = in_array($type, ['listAdd', 'listRemove', 'listCreate', 'listDelete'], true);
    $list = $op->list ?? null;
    if ($needsList) {
        if (!is_string($list) || trim($list) === '' || strlen($list) > 300) return "$type: bad list name";
    }

    switch ($type) {
        case 'watch':
        case 'unwatch':
            $eps = $op->episodes ?? null;
            if (!is_array($eps) || count($eps) > 5000) return "$type: bad episodes";
            foreach ($eps as $e) if (!is_string($e) || !preg_match(TVF_EP_KEY_RE, $e)) return "$type: bad episode key";
            $marks = tvf_marks_object($d, $key);
            if ($type === 'watch') {
                $value = tvf_clean_at($op->at ?? null, $now);
                if ($value === null) return 'watch: bad time';
                foreach ($eps as $e) if (!property_exists($marks, $e)) $marks->{$e} = $value;
            } else {
                foreach ($eps as $e) unset($marks->{$e});
            }
            if (count(get_object_vars($marks)) > 0) $d->watchedEpisodes->{$key} = $marks;
            else unset($d->watchedEpisodes->{$key});
            return null;
        case 'follow':
            if (!tvf_list_contains($d->followedShows, $id)) $d->followedShows[] = $id;
            return null;
        case 'unfollow':
            $d->followedShows = tvf_list_without($d->followedShows, $id);
            return null;
        case 'listAdd':
            if (!isset($d->userLists->{$list}) || !is_array($d->userLists->{$list})) $d->userLists->{$list} = [];
            if (!tvf_list_contains($d->userLists->{$list}, $id)) $d->userLists->{$list}[] = $id;
            return null;
        case 'listRemove':
            if (isset($d->userLists->{$list}) && is_array($d->userLists->{$list})) {
                $d->userLists->{$list} = tvf_list_without($d->userLists->{$list}, $id);
            }
            return null;
        case 'listCreate':
            if (!isset($d->userLists->{$list})) $d->userLists->{$list} = [];
            return null;
        case 'listDelete':
            if (in_array($list, TVF_PROTECTED_LISTS, true)) return 'Protected list.';
            unset($d->userLists->{$list});
            return null;
        case 'upsertShow':
            $show = $op->show ?? null;
            if (!is_object($show)) return 'upsertShow: missing show';
            if (tvf_id_key($show->id ?? '') !== $key) return 'upsertShow: id mismatch';
            if (strlen(json_encode($show)) > 200000) return 'upsertShow: too large';
            $old = $d->showData->{$key} ?? null;
            $merged = is_object($old) ? $old : new stdClass();
            foreach (get_object_vars($show) as $k => $v) {
                if ($k === 'added_date') continue;
                $merged->{$k} = $v;
            }
            if (!is_object($old) || !isset($old->added_date)) {
                $added = $show->added_date ?? null;
                $merged->added_date = (is_string($added) && preg_match('/^\d{4}-\d{2}-\d{2}$/', $added)) ? $added : gmdate('Y-m-d', $now);
            }
            $d->showData->{$key} = $merged;
            return null;
        case 'pruneShow':
            if (isset($d->showData->{$key}) && tvf_is_orphan($d, $key)) unset($d->showData->{$key});
            return null;
        default:
            return "unknown operation \"$type\"";
    }
}

// Missing keys or empty arrays where objects belong (another client's quirk) become what the web app expects.
function tvf_normalize($d) {
    if (!is_object($d)) $d = new stdClass();
    foreach (['userLists', 'watchedEpisodes', 'showData'] as $k) {
        if (!isset($d->{$k}) || (is_array($d->{$k}) && count($d->{$k}) === 0)) $d->{$k} = new stdClass();
    }
    if (!isset($d->followedShows) || !is_array($d->followedShows)) $d->followedShows = [];
    return $d;
}

// Applies a whole batch to a copy; returns [document, error]. Nothing is applied when any operation is invalid.
function tvf_apply_batch($d, $ops, $now) {
    $copy = json_decode(tvf_encode($d));
    foreach ($ops as $i => $op) {
        $err = tvf_apply_op($copy, $op, $now);
        if ($err !== null) return [null, "Operation " . ($i + 1) . ": $err"];
    }
    return [$copy, null];
}

// Owner decision 2026-12-08: the day-only dates ("YYYY-MM-DD") in watchedEpisodes were added at random and are not
// watch dates; each becomes true. Full timestamps (written by nowfrog and the patched web app) are kept.
// Legacy arrays become objects. Returns [document, changedCount].
function tvf_strip_fake_dates($d) {
    $changed = 0;
    if (!isset($d->watchedEpisodes) || !is_object($d->watchedEpisodes)) return [$d, 0];
    foreach (get_object_vars($d->watchedEpisodes) as $show => $marks) {
        if (is_array($marks)) {
            $o = new stdClass();
            foreach ($marks as $k) if (is_string($k)) { $o->{$k} = true; $changed++; }
            $d->watchedEpisodes->{$show} = $o;
            continue;
        }
        if (!is_object($marks)) continue;
        foreach (get_object_vars($marks) as $k => $v) {
            if (is_string($v) && preg_match('/^\d{4}-\d{2}-\d{2}$/', $v)) {
                $marks->{$k} = true;
                $changed++;
            }
        }
    }
    return [$d, $changed];
}

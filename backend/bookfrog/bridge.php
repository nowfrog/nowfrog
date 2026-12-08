<?php
/**
 * BookFrog bridge for the nowfrog iOS app (backend/bookfrog/DEPLOY.md).
 *
 * Additive: it sits next to api.php and works on the same data files, so the web app keeps working.
 * What it adds (dossier section 8): long-lived device tokens, a revision for cheap refreshes, small idempotent
 * writes (patch instead of whole-object replace, one list operation at a time), covers that update their book,
 * reading-activity events, and the lookups behind a login.
 *
 * No secret lives in this file: the admin password hash and the Google Books key are read from
 * data/.secrets.php when it exists, otherwise from api.php itself.
 */
declare(strict_types=1);

header('Content-Type: application/json; charset=utf-8');
header('Cache-Control: no-store');
header('X-Content-Type-Options: nosniff');

const BF_DATA = __DIR__ . '/data';
const BF_BOOKS = BF_DATA . '/books.json';
const BF_LISTS = BF_DATA . '/lists.json';
const BF_EVENTS = BF_DATA . '/events.json';
const BF_TOKENS = BF_DATA . '/.tokens.json';
const BF_FAILS = BF_DATA . '/.login-failures.json';
const BF_COVERS = __DIR__ . '/covers';
const BF_TOKEN_DAYS = 365;
const BF_MAX_FAILS = 5;          // per IP …
const BF_FAIL_WINDOW = 900;      // … in 15 minutes
const BF_EVENT_KINDS = ['added', 'started', 'finished', 'abandoned', 'read', 'edited', 'deleted'];

if (!is_dir(BF_DATA)) mkdir(BF_DATA, 0755, true);

// ---------------------------------------------------------------- helpers

function bf_respond($data, int $code = 200): void {
    http_response_code($code);
    echo json_encode($data, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
    exit;
}

function bf_fail(int $code, string $message): void {
    bf_respond(['error' => $message], $code);
}

function bf_read(string $file): array {
    if (!is_file($file)) return [];
    $data = json_decode((string)file_get_contents($file), true);
    return is_array($data) ? $data : [];
}

/** Same format as api.php (pretty, unescaped unicode), written to a temporary file and renamed: readers never see half a file. */
function bf_write(string $file, $data): void {
    $json = json_encode($data, JSON_UNESCAPED_UNICODE | JSON_PRETTY_PRINT);
    if ($json === false) bf_fail(500, 'Could not encode data');
    $tmp = $file . '.tmp-' . bin2hex(random_bytes(4));
    if (file_put_contents($tmp, $json, LOCK_EX) === false || !rename($tmp, $file)) {
        @unlink($tmp);
        bf_fail(500, 'Could not save data');
    }
}

/** Serialises every write of the bridge (read, change, write). */
function bf_locked(callable $fn) {
    $h = fopen(BF_DATA . '/.bridge.lock', 'c');
    flock($h, LOCK_EX);
    try {
        return $fn();
    } finally {
        flock($h, LOCK_UN);
        fclose($h);
    }
}

function bf_rev(): string {
    $b = is_file(BF_BOOKS) ? (string)file_get_contents(BF_BOOKS) : '';
    $l = is_file(BF_LISTS) ? (string)file_get_contents(BF_LISTS) : '';
    return substr(md5($b . "\n" . $l), 0, 16);
}

function bf_now_ms(): int {
    return (int)round(microtime(true) * 1000);
}

function bf_secret(string $name): string {
    static $cache = null;
    if ($cache === null) {
        $cache = [];
        $file = BF_DATA . '/.secrets.php';
        if (is_file($file)) {
            $v = include $file;
            if (is_array($v)) $cache = $v;
        }
        $api = (string)@file_get_contents(__DIR__ . '/api.php');
        if (empty($cache['adminHash']) && preg_match("/define\\(\\s*'ADMIN_HASH'\\s*,\\s*'([^']+)'\\s*\\)/", $api, $m)) {
            $cache['adminHash'] = $m[1];
        }
        if (empty($cache['googleKey']) && preg_match("/\\\$gkey\\s*=\\s*'([^']+)'/", $api, $m)) {
            $cache['googleKey'] = $m[1];
        }
    }
    return (string)($cache[$name] ?? '');
}

/** Ids come from BookBuddy (uppercase UUIDs, bb_<n>) and from the apps (lowercase UUIDs). */
function bf_id($v): string {
    $id = is_string($v) ? trim($v) : (is_int($v) ? (string)$v : '');
    if ($id === '' || strlen($id) > 100 || preg_match('/[\x00-\x1f\/\\\\]/', $id)) bf_fail(400, 'Invalid id');
    return $id;
}

function bf_ids($v): array {
    if (!is_array($v)) bf_fail(400, 'Invalid ids');
    return array_values(array_unique(array_map('bf_id', $v)));
}

function bf_safe_id(string $id): string {
    return preg_replace('/[^A-Za-z0-9_-]/', '', $id) ?: 'book';
}

function bf_index(array $items, string $id): int {
    foreach ($items as $i => $item) {
        if (($item['id'] ?? null) === $id) return $i;
    }
    return -1;
}

/** Real images only, extension taken from the bytes (dossier bug 3). */
function bf_image(?string $bytes): ?array {
    if ($bytes === null || $bytes === '' || strlen($bytes) > 8 * 1024 * 1024) return null;
    $info = @getimagesizefromstring($bytes);
    if (!$info) return null;
    $ext = [IMAGETYPE_JPEG => 'jpg', IMAGETYPE_PNG => 'png', IMAGETYPE_WEBP => 'webp', IMAGETYPE_GIF => 'gif'][$info[2]] ?? null;
    return $ext ? [$bytes, $ext] : null;
}

function bf_data_url_image(string $dataUrl): ?array {
    if (!preg_match('/^data:image\/[a-z0-9.+-]+;base64,(.+)$/is', $dataUrl, $m)) return null;
    $bytes = base64_decode($m[1], true);
    return bf_image($bytes === false ? null : $bytes);
}

/** A new name on every upload, so no cache (phone, browser, service worker) shows a stale cover. */
function bf_write_cover(string $bookId, string $bytes, string $ext): string {
    if (!is_dir(BF_COVERS)) mkdir(BF_COVERS, 0755, true);
    $name = 'cover_' . bf_safe_id($bookId) . '_' . bf_now_ms() . '.' . $ext;
    if (file_put_contents(BF_COVERS . '/' . $name, $bytes, LOCK_EX) === false) bf_fail(500, 'Could not save the cover');
    return $name;
}

/** Moves a cover that no book uses any more into covers/.trash/ (recoverable). */
function bf_trash_cover(string $name, array $books): void {
    $name = basename($name);
    if ($name === '' || $name === '.' || $name === '..') return;
    foreach ($books as $b) {
        if (($b['cover'] ?? '') === $name) return;
    }
    $src = BF_COVERS . '/' . $name;
    if (!is_file($src)) return;
    if (!is_dir(BF_COVERS . '/.trash')) mkdir(BF_COVERS . '/.trash', 0755, true);
    @rename($src, BF_COVERS . '/.trash/' . $name);
}

function bf_clean_book(array $book): array {
    unset($book['coverData']); // never stored as base64 (import only)
    return $book;
}

// ---------------------------------------------------------------- auth

function bf_token(): string {
    $t = (string)($_SERVER['HTTP_X_AUTH_TOKEN'] ?? '');
    if ($t === '') {
        $h = (string)($_SERVER['HTTP_AUTHORIZATION'] ?? $_SERVER['REDIRECT_HTTP_AUTHORIZATION'] ?? '');
        if (stripos($h, 'Bearer ') === 0) $t = substr($h, 7);
    }
    return trim($t);
}

/** The device record of the token, or 401. Tokens are stored as SHA-256 hashes only. */
function bf_require_token(): array {
    $t = bf_token();
    if ($t === '') bf_fail(401, 'Unauthorized');
    $hash = hash('sha256', $t);
    foreach (bf_read(BF_TOKENS) as $rec) {
        if (isset($rec['hash']) && hash_equals((string)$rec['hash'], $hash)) {
            if ((int)($rec['expiresAt'] ?? 0) < time()) bf_fail(401, 'Login expired');
            return $rec;
        }
    }
    bf_fail(401, 'Unauthorized');
    return [];
}

function bf_client_ip(): string {
    return (string)($_SERVER['REMOTE_ADDR'] ?? 'unknown');
}

// ---------------------------------------------------------------- request

$method = $_SERVER['REQUEST_METHOD'] ?? 'GET';
$action = (string)($_GET['action'] ?? '');
$input = [];
if ($method === 'POST') {
    // A cross-site <form> cannot send JSON: writes are safe from CSRF even without the token check.
    if (stripos((string)($_SERVER['CONTENT_TYPE'] ?? ''), 'application/json') !== 0) bf_fail(415, 'JSON body required');
    $decoded = json_decode((string)file_get_contents('php://input'), true);
    if (!is_array($decoded)) bf_fail(400, 'Invalid JSON');
    $input = $decoded;
} elseif ($method !== 'GET') {
    bf_fail(405, 'Method not allowed');
}

$reads = ['library', 'events', 'status'];
if (in_array($action, $reads, true) && $method !== 'GET') bf_fail(405, 'Use GET');
if (!in_array($action, $reads, true) && $method !== 'POST') bf_fail(405, 'Use POST');

switch ($action) {

    // ------------------------------------------------------------ auth

    case 'login':
        $ip = bf_client_ip();
        $now = time();
        $fails = bf_locked(function () use ($ip, $now) {
            $all = bf_read(BF_FAILS);
            foreach ($all as $k => $list) {
                $all[$k] = array_values(array_filter((array)$list, fn($t) => $now - (int)$t < BF_FAIL_WINDOW));
                if (!$all[$k]) unset($all[$k]);
            }
            bf_write(BF_FAILS, $all ?: new stdClass());
            return count($all[$ip] ?? []);
        });
        if ($fails >= BF_MAX_FAILS) bf_fail(429, 'Too many attempts. Try again in 15 minutes.');
        $hash = bf_secret('adminHash');
        if ($hash === '') bf_fail(500, 'Login is not configured');
        if (!password_verify((string)($input['password'] ?? ''), $hash)) {
            bf_locked(function () use ($ip, $now) {
                $all = bf_read(BF_FAILS);
                $all[$ip][] = $now;
                bf_write(BF_FAILS, $all);
            });
            sleep(2);
            bf_fail(403, 'Wrong password');
        }
        $token = bin2hex(random_bytes(32));
        $expires = $now + BF_TOKEN_DAYS * 86400;
        $device = mb_substr(trim((string)($input['deviceName'] ?? 'Device')), 0, 80) ?: 'Device';
        bf_locked(function () use ($token, $expires, $device, $now) {
            $tokens = array_values(array_filter(bf_read(BF_TOKENS), fn($r) => (int)($r['expiresAt'] ?? 0) > $now));
            $tokens[] = ['hash' => hash('sha256', $token), 'device' => $device, 'createdAt' => $now, 'expiresAt' => $expires];
            bf_write(BF_TOKENS, $tokens);
        });
        bf_respond(['token' => $token, 'expiresAt' => gmdate('Y-m-d\TH:i:s\Z', $expires)]);
        break;

    case 'logout':
        $rec = bf_require_token();
        bf_locked(function () use ($rec) {
            $tokens = array_values(array_filter(bf_read(BF_TOKENS), fn($r) => ($r['hash'] ?? '') !== $rec['hash']));
            bf_write(BF_TOKENS, $tokens);
        });
        bf_respond(['success' => true]);
        break;

    case 'status':
        $t = bf_token();
        $ok = false;
        if ($t !== '') {
            $hash = hash('sha256', $t);
            foreach (bf_read(BF_TOKENS) as $r) {
                if (hash_equals((string)($r['hash'] ?? ''), $hash) && (int)($r['expiresAt'] ?? 0) > time()) $ok = true;
            }
        }
        bf_respond(['loggedIn' => $ok, 'rev' => bf_rev()]);
        break;

    // ------------------------------------------------------------ reads (public, like getBooks/getLists)

    case 'library':
        $rev = bf_rev();
        if (isset($_GET['rev']) && hash_equals($rev, (string)$_GET['rev'])) {
            bf_respond(['rev' => $rev, 'unchanged' => true]);
        }
        bf_respond(['rev' => $rev, 'serverTime' => bf_now_ms(), 'books' => bf_read(BF_BOOKS), 'lists' => bf_read(BF_LISTS)]);
        break;

    case 'events':
        bf_require_token();
        $events = bf_read(BF_EVENTS);
        $after = max(0, (int)($_GET['after'] ?? 0));
        if ($after > count($events)) $after = 0; // the file was reset: start over
        bf_respond(['events' => array_slice($events, $after), 'next' => count($events)]);
        break;

    // ------------------------------------------------------------ books

    case 'createBook':
        bf_require_token();
        $book = $input['book'] ?? null;
        if (!is_array($book)) bf_fail(400, 'Invalid book data');
        $book['id'] = bf_id($book['id'] ?? '');
        $result = bf_locked(function () use ($book) {
            $books = bf_read(BF_BOOKS);
            $i = bf_index($books, $book['id']);
            if ($i >= 0) {
                // A replay of a create that already arrived: merge, never duplicate.
                $books[$i] = array_merge($books[$i], bf_clean_book($book));
                $books[$i]['updatedAt'] = bf_now_ms();
                $saved = $books[$i];
            } else {
                $book = bf_clean_book($book);
                $book['_added'] = $book['_added'] ?? bf_now_ms();
                $book['updatedAt'] = bf_now_ms();
                $books[] = $book;
                $saved = $book;
            }
            bf_write(BF_BOOKS, $books);
            return $saved;
        });
        bf_respond(['success' => true, 'book' => $result, 'rev' => bf_rev()]);
        break;

    case 'patchBook':
        bf_require_token();
        $id = bf_id($input['id'] ?? '');
        $fields = $input['fields'] ?? null;
        if (!is_array($fields)) bf_fail(400, 'Invalid fields');
        $result = bf_locked(function () use ($id, $fields) {
            $books = bf_read(BF_BOOKS);
            $i = bf_index($books, $id);
            if ($i < 0) return null;
            foreach ($fields as $key => $value) {
                if ($key === 'id' || $key === 'coverData' || !is_string($key)) continue;
                if ($value === null) unset($books[$i][$key]); else $books[$i][$key] = $value;
            }
            $books[$i]['updatedAt'] = bf_now_ms();
            bf_write(BF_BOOKS, $books);
            return $books[$i];
        });
        if ($result === null) bf_fail(404, 'Book not found');
        bf_respond(['success' => true, 'book' => $result, 'rev' => bf_rev()]);
        break;

    case 'deleteBook':
        bf_require_token();
        $id = bf_id($input['id'] ?? '');
        bf_locked(function () use ($id) {
            $books = bf_read(BF_BOOKS);
            $gone = array_values(array_filter($books, fn($b) => ($b['id'] ?? null) === $id));
            $books = array_values(array_filter($books, fn($b) => ($b['id'] ?? null) !== $id));
            bf_write(BF_BOOKS, $books);
            $lists = bf_read(BF_LISTS);
            foreach ($lists as &$l) {
                $l['bookIds'] = array_values(array_filter($l['bookIds'] ?? [], fn($x) => $x !== $id));
            }
            unset($l);
            bf_write(BF_LISTS, $lists);
            foreach ($gone as $g) bf_trash_cover((string)($g['cover'] ?? ''), $books);
        });
        bf_respond(['success' => true, 'rev' => bf_rev()]);
        break;

    case 'clearBooks':
        bf_require_token();
        bf_locked(function () {
            $books = bf_read(BF_BOOKS);
            bf_write(BF_BOOKS, []);
            $lists = bf_read(BF_LISTS);
            foreach ($lists as &$l) $l['bookIds'] = [];
            unset($l);
            bf_write(BF_LISTS, $lists);
            foreach ($books as $b) bf_trash_cover((string)($b['cover'] ?? ''), []);
        });
        bf_respond(['success' => true, 'rev' => bf_rev()]);
        break;

    // ------------------------------------------------------------ covers

    case 'uploadCover':
        bf_require_token();
        $bookId = bf_id($input['bookId'] ?? '');
        $img = bf_data_url_image((string)($input['dataUrl'] ?? ''));
        if (!$img) bf_fail(400, 'Not a JPEG, PNG, WebP or GIF image');
        $name = bf_locked(function () use ($bookId, $img) {
            $name = bf_write_cover($bookId, $img[0], $img[1]);
            $books = bf_read(BF_BOOKS);
            $i = bf_index($books, $bookId);
            if ($i >= 0) {
                $old = (string)($books[$i]['cover'] ?? '');
                $books[$i]['cover'] = $name;
                $books[$i]['updatedAt'] = bf_now_ms();
                bf_write(BF_BOOKS, $books);
                bf_trash_cover($old, $books);
            }
            return $name;
        });
        bf_respond(['success' => true, 'cover' => $name, 'rev' => bf_rev()]);
        break;

    case 'deleteCover':
        bf_require_token();
        $bookId = bf_id($input['bookId'] ?? '');
        bf_locked(function () use ($bookId) {
            $books = bf_read(BF_BOOKS);
            $i = bf_index($books, $bookId);
            if ($i < 0) return;
            $old = (string)($books[$i]['cover'] ?? '');
            $books[$i]['cover'] = '';
            $books[$i]['updatedAt'] = bf_now_ms();
            bf_write(BF_BOOKS, $books);
            bf_trash_cover($old, $books);
        });
        bf_respond(['success' => true, 'rev' => bf_rev()]);
        break;

    // ------------------------------------------------------------ lists (one operation at a time)

    case 'createList':
        bf_require_token();
        $id = bf_id($input['id'] ?? '');
        $name = trim((string)($input['name'] ?? ''));
        if ($name === '' || mb_strlen($name) > 200) bf_fail(400, 'Invalid name');
        $list = bf_locked(function () use ($id, $name) {
            $lists = bf_read(BF_LISTS);
            $i = bf_index($lists, $id);
            if ($i >= 0) return $lists[$i]; // replay
            $list = ['id' => $id, 'name' => $name, 'bookIds' => [], 'created' => bf_now_ms()];
            $lists[] = $list;
            bf_write(BF_LISTS, $lists);
            return $list;
        });
        bf_respond(['success' => true, 'list' => $list, 'rev' => bf_rev()]);
        break;

    case 'renameList':
    case 'deleteList':
    case 'addToList':
    case 'removeFromList':
    case 'reorderList':
        bf_require_token();
        $listId = bf_id($input['id'] ?? $input['listId'] ?? '');
        $name = trim((string)($input['name'] ?? ''));
        if ($action === 'renameList' && ($name === '' || mb_strlen($name) > 200)) bf_fail(400, 'Invalid name');
        $bookIds = in_array($action, ['addToList', 'removeFromList', 'reorderList'], true) ? bf_ids($input['bookIds'] ?? null) : [];
        $list = bf_locked(function () use ($action, $listId, $name, $bookIds) {
            $lists = bf_read(BF_LISTS);
            $i = bf_index($lists, $listId);
            if ($i < 0) return $action === 'deleteList' ? [] : null;
            $ids = array_values($lists[$i]['bookIds'] ?? []);
            switch ($action) {
                case 'renameList':
                    $lists[$i]['name'] = $name;
                    break;
                case 'deleteList':
                    array_splice($lists, $i, 1);
                    bf_write(BF_LISTS, $lists);
                    return [];
                case 'addToList':
                    foreach ($bookIds as $b) if (!in_array($b, $ids, true)) $ids[] = $b;
                    break;
                case 'removeFromList':
                    $ids = array_values(array_filter($ids, fn($x) => !in_array($x, $bookIds, true)));
                    break;
                case 'reorderList':
                    // The given ids first, in that order; the others after, as they were.
                    $front = array_values(array_filter($bookIds, fn($x) => in_array($x, $ids, true)));
                    $rest = array_values(array_filter($ids, fn($x) => !in_array($x, $front, true)));
                    $ids = array_merge($front, $rest);
                    break;
            }
            $lists[$i]['bookIds'] = $ids;
            bf_write(BF_LISTS, $lists);
            return $lists[$i];
        });
        if ($list === null) bf_fail(404, 'List not found');
        bf_respond(['success' => true, 'list' => $list ?: null, 'rev' => bf_rev()]);
        break;

    case 'reorderLists':
        bf_require_token();
        $ids = bf_ids($input['ids'] ?? null);
        bf_locked(function () use ($ids) {
            $lists = bf_read(BF_LISTS);
            $rank = array_flip($ids);
            $keyed = [];
            foreach ($lists as $pos => $l) $keyed[] = [$rank[$l['id'] ?? ''] ?? (count($ids) + $pos), $pos, $l];
            usort($keyed, fn($a, $b) => [$a[0], $a[1]] <=> [$b[0], $b[1]]);
            bf_write(BF_LISTS, array_map(fn($k) => $k[2], $keyed));
        });
        bf_respond(['success' => true, 'rev' => bf_rev()]);
        break;

    // ------------------------------------------------------------ activity (design 6b)

    case 'addEvents':
        bf_require_token();
        $incoming = $input['events'] ?? null;
        if (!is_array($incoming)) bf_fail(400, 'Invalid events');
        $clean = [];
        foreach ($incoming as $e) {
            if (!is_array($e)) continue;
            $id = (string)($e['id'] ?? '');
            $kind = (string)($e['kind'] ?? '');
            $at = (string)($e['at'] ?? '');
            if (!preg_match('/^[0-9A-Fa-f-]{36}$/', $id) || !in_array($kind, BF_EVENT_KINDS, true)) continue;
            if (!preg_match('/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z$/', $at)) continue;
            $event = [
                'id' => strtoupper($id),
                'section' => 'books',
                'kind' => $kind,
                'itemId' => mb_substr((string)($e['itemId'] ?? ''), 0, 100),
                'title' => mb_substr((string)($e['title'] ?? ''), 0, 500),
                'at' => $at,
            ];
            if (isset($e['value']) && is_numeric($e['value'])) $event['value'] = $e['value'] + 0;
            $clean[] = $event;
        }
        $added = bf_locked(function () use ($clean) {
            $events = bf_read(BF_EVENTS);
            $seen = array_flip(array_map(fn($e) => strtoupper((string)($e['id'] ?? '')), $events));
            $n = 0;
            foreach ($clean as $e) {
                if (isset($seen[$e['id']])) continue; // replay
                $events[] = $e;
                $seen[$e['id']] = true;
                $n++;
            }
            if ($n) bf_write(BF_EVENTS, $events);
            return $n;
        });
        bf_respond(['success' => true, 'added' => $added]);
        break;

    // ------------------------------------------------------------ import (restore)

    case 'importBooks':
        bf_require_token();
        $incoming = $input['books'] ?? null;
        if (!is_array($incoming)) bf_fail(400, 'Invalid data');
        $result = bf_locked(function () use ($incoming) {
            $books = bf_read(BF_BOOKS);
            $converted = 0;
            foreach ($incoming as $nb) {
                if (!is_array($nb)) continue;
                $nb['id'] = bf_id($nb['id'] ?? '');
                if (!empty($nb['coverData'])) {
                    $img = bf_data_url_image((string)$nb['coverData']);
                    if ($img) {
                        $nb['cover'] = bf_write_cover($nb['id'], $img[0], $img[1]);
                        $converted++;
                    }
                }
                $nb = bf_clean_book($nb);
                $nb['_added'] = $nb['_added'] ?? bf_now_ms();
                $i = bf_index($books, $nb['id']);
                if ($i >= 0) $books[$i] = $nb; else $books[] = $nb;
            }
            bf_write(BF_BOOKS, $books);
            return ['count' => count($books), 'coversConverted' => $converted];
        });
        bf_respond(['success' => true] + $result + ['rev' => bf_rev()]);
        break;

    case 'importLists':
        bf_require_token();
        $incoming = $input['lists'] ?? null;
        if (!is_array($incoming)) bf_fail(400, 'Invalid lists');
        bf_locked(function () use ($incoming) {
            $lists = bf_read(BF_LISTS);
            foreach ($incoming as $l) {
                if (!is_array($l)) continue;
                $l['id'] = bf_id($l['id'] ?? '');
                $l['name'] = (string)($l['name'] ?? '');
                $l['bookIds'] = array_values(array_filter((array)($l['bookIds'] ?? []), 'is_string'));
                $l['created'] = $l['created'] ?? bf_now_ms();
                $i = bf_index($lists, $l['id']);
                if ($i >= 0) $lists[$i] = $l; else $lists[] = $l;
            }
            bf_write(BF_LISTS, $lists);
        });
        bf_respond(['success' => true, 'rev' => bf_rev()]);
        break;

    // ------------------------------------------------------------ lookups (login required: the Google quota)

    case 'lookupISBN':
        bf_require_token();
        $isbn = preg_replace('/[^0-9Xx]/', '', (string)($input['isbn'] ?? ''));
        if ($isbn === '') bf_fail(400, 'Missing ISBN');
        $ctx = stream_context_create(['http' => ['timeout' => 8]]);
        $key = bf_secret('googleKey');
        $gurl = 'https://www.googleapis.com/books/v1/volumes?q=isbn:' . urlencode($isbn) . '&maxResults=5'
            . ($key !== '' ? '&key=' . urlencode($key) : '');
        $g = json_decode((string)@file_get_contents($gurl, false, $ctx), true);
        if (!empty($g['items'])) bf_respond(['source' => 'google', 'items' => $g['items']]);

        $ol = json_decode((string)@file_get_contents('https://openlibrary.org/isbn/' . urlencode($isbn) . '.json', false, $ctx), true);
        if (!empty($ol['title'])) {
            $authors = [];
            foreach ($ol['authors'] ?? [] as $a) {
                $akey = (string)($a['key'] ?? '');
                if (!preg_match('#^/authors/[A-Za-z0-9]+$#', $akey)) continue;
                $ad = json_decode((string)@file_get_contents('https://openlibrary.org' . $akey . '.json', false, $ctx), true);
                if (!empty($ad['name'])) $authors[] = $ad['name'];
            }
            $cover = '';
            if (!empty($ol['covers'][0]) && (int)$ol['covers'][0] > 0) {
                $cover = 'https://covers.openlibrary.org/b/id/' . (int)$ol['covers'][0] . '-L.jpg';
            }
            bf_respond(['source' => 'openlibrary', 'book' => [
                'title' => $ol['title'] ?? '',
                'subtitle' => $ol['subtitle'] ?? '',
                'authors' => $authors,
                'publishers' => $ol['publishers'] ?? [],
                'publish_date' => $ol['publish_date'] ?? '',
                'pages' => $ol['number_of_pages'] ?? 0,
                'cover' => $cover,
            ]]);
        }
        bf_respond(['source' => 'none', 'error' => 'Book not found']);
        break;

    case 'lookupTitle':
        bf_require_token();
        $title = trim((string)($input['title'] ?? ''));
        if ($title === '') bf_fail(400, 'Missing title');
        $ctx = stream_context_create(['http' => ['timeout' => 8]]);
        $key = bf_secret('googleKey');
        $gurl = 'https://www.googleapis.com/books/v1/volumes?q=intitle:' . urlencode($title) . '&maxResults=10'
            . ($key !== '' ? '&key=' . urlencode($key) : '');
        $g = json_decode((string)@file_get_contents($gurl, false, $ctx), true);
        if (!empty($g['items'])) bf_respond(['source' => 'google', 'items' => $g['items']]);
        bf_respond(['source' => 'none', 'error' => 'No books found']);
        break;

    default:
        bf_fail(404, 'Unknown action');
}

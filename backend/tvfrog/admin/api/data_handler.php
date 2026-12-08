<?php
// TVfrog data file endpoint, patched for nowfrog (replaces the 2026-11-07 version; same URL, same answers for the
// web app). Additions, all backward compatible:
//  - GET sends an ETag and answers 304 to If-None-Match (the web app sends neither header: unchanged for it).
//  - POST refuses anything that is not a TVfrog document (the original stored any valid JSON, even null).
//  - POST refuses a save that would wipe more than half of the shows or watched episodes: the web app's
//    "failed load, then save an empty document" data-loss bug. Header X-TVfrog-Force: 1 overrides (admin only).
//  - POST honours If-Match: a copy older than the file gets 412 instead of overwriting newer changes.
//  - POST takes the same lock as ops.php, keeps daily backups in data/backups/, and writes atomically.
//  - Other methods get 405 (the original answered an empty 200).

require __DIR__ . '/_tvfrog_common.php';
header('Content-Type: application/json');

tvf_require_auth();

if ($_SERVER['REQUEST_METHOD'] === 'GET') {
    $raw = tvf_read_raw();
    if ($raw === null) {
        $lock = tvf_lock();
        $raw = tvf_read_raw();
        if ($raw === null) {
            $raw = tvf_default_raw();
            tvf_write_raw($raw);
        }
        tvf_unlock($lock);
    }
    $etag = tvf_etag($raw);
    header('ETag: ' . $etag);
    header('Cache-Control: no-cache');
    $ifNone = trim($_SERVER['HTTP_IF_NONE_MATCH'] ?? '');
    if ($ifNone !== '' && tvf_etag_matches($ifNone, $etag)) {
        http_response_code(304);
        exit;
    }
    echo $raw;
    exit;
}

if ($_SERVER['REQUEST_METHOD'] !== 'POST') tvf_fail(405, 'Method not allowed.');

$json = file_get_contents('php://input');
if (!$json) tvf_fail(400, 'No data.');
$doc = json_decode($json);
if ($doc === null && json_last_error() !== JSON_ERROR_NONE) tvf_fail(400, 'Invalid JSON.');
$problem = tvf_validate_document($doc);
if ($problem !== null) tvf_fail(400, "Invalid data: $problem.");

$lock = tvf_lock();
$current = tvf_read_raw();
$currentEtag = $current === null ? null : tvf_etag($current);

$ifMatch = trim($_SERVER['HTTP_IF_MATCH'] ?? '');
if ($ifMatch !== '' && $currentEtag !== null && !tvf_etag_matches($ifMatch, $currentEtag)) {
    tvf_unlock($lock);
    tvf_fail(412, 'Conflict: the data changed since it was loaded. Reload and try again.', ['etag' => $currentEtag]);
}

if (($_SERVER['HTTP_X_TVFROG_FORCE'] ?? '') !== '1' && $current !== null) {
    $shrink = tvf_shrink_check(json_decode($current), $doc);
    if ($shrink !== null) {
        tvf_unlock($lock);
        tvf_fail(409, $shrink);
    }
}

tvf_backup($current);
if (!tvf_write_raw($json)) {
    tvf_unlock($lock);
    tvf_fail(500, 'Write failed.');
}
tvf_unlock($lock);
echo json_encode(['success' => true, 'etag' => tvf_etag($json)]);

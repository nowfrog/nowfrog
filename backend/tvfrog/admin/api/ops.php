<?php
// TVfrog bridge for nowfrog: small, idempotent changes applied under one file lock, instead of rewriting the whole
// file from a copy that may be old (the web app's last-writer-wins). New file; nothing else changes behaviour.
//
//   POST {"opId": "<uuid>", "ops": [ {"type": "watch", "showId": 4, "episodes": ["1-2"], "at": "2026-12-08T21:14:05Z"}, ... ]}
//   -> {"success": true, "applied": N, "duplicate": false, "before": "<etag>", "etag": "<etag>"}
//
// Operation types (same rules as nowfrog's TVOp): watch, unwatch, follow, unfollow, listAdd, listRemove,
// listCreate, listDelete (Favourites, Watchlist and Seen are protected), upsertShow (keeps the first added_date),
// pruneShow (only a show in no list, not followed, nothing watched).
// A batch is applied whole or not at all. A batch whose opId was already applied answers duplicate: true.
// "before" is the file's ETag before the batch: a client whose copy had that ETag knows its copy plus the batch is
// now exactly the server's file.

require __DIR__ . '/_tvfrog_common.php';
header('Content-Type: application/json');
header('Cache-Control: no-store');

tvf_require_auth();
if ($_SERVER['REQUEST_METHOD'] !== 'POST') tvf_fail(405, 'Method not allowed.');

$body = json_decode(file_get_contents('php://input'));
if (!is_object($body)) tvf_fail(400, 'Invalid JSON.');
$opId = $body->opId ?? null;
if (!is_string($opId) || !preg_match('/^[A-Za-z0-9-]{8,64}$/', $opId)) tvf_fail(400, 'Missing opId.');
$ops = $body->ops ?? null;
if (!is_array($ops) || count($ops) === 0 || count($ops) > 2000) tvf_fail(400, 'Missing ops.');

$lock = tvf_lock();
$raw = tvf_read_raw();
if ($raw === null) $raw = tvf_default_raw();
$before = tvf_etag($raw);

$seen = json_decode(@file_get_contents(TVF_OPS_SEEN_FILE) ?: '[]', true);
if (!is_array($seen)) $seen = [];
if (in_array($opId, $seen, true)) {
    tvf_unlock($lock);
    tvf_json(200, ['success' => true, 'applied' => 0, 'duplicate' => true, 'before' => $before, 'etag' => $before]);
}

$doc = json_decode($raw);
if (!is_object($doc)) {
    tvf_unlock($lock);
    tvf_fail(500, 'The data file is damaged; nothing was changed.');
}
$doc = tvf_normalize($doc);
[$next, $err] = tvf_apply_batch($doc, $ops, time());
if ($err !== null) {
    tvf_unlock($lock);
    tvf_fail(400, $err);
}

$out = tvf_encode($next);
if ($out === false || $out === '') {
    tvf_unlock($lock);
    tvf_fail(500, 'Encoding failed; nothing was changed.');
}
tvf_backup($raw);
if (!tvf_write_raw($out)) {
    tvf_unlock($lock);
    tvf_fail(500, 'Write failed.');
}
$seen[] = $opId;
if (count($seen) > TVF_OPS_SEEN_KEPT) $seen = array_slice($seen, -TVF_OPS_SEEN_KEPT);
@file_put_contents(TVF_OPS_SEEN_FILE, json_encode($seen));
tvf_unlock($lock);

tvf_json(200, ['success' => true, 'applied' => count($ops), 'duplicate' => false, 'before' => $before, 'etag' => tvf_etag($out)]);

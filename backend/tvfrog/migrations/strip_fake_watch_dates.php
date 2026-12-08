<?php
// One-time migration (owner decision 2026-12-08): the watch dates already in data/app_data.json were added at
// random, so they are not real. Every day-only value "YYYY-MM-DD" in watchedEpisodes becomes true (watched, no
// date). Full timestamps ("2026-12-09T21:14:05Z", written by nowfrog and the patched web app) are real and kept.
// Legacy arrays ["1-1", ...] become {"1-1": true}. No backfill. Running it twice changes nothing the second time.
//
// Dry run by default: it reports what it would change and writes nothing.
//
// A) On the server (FTP only): upload this file to /tvfrog/admin/api/ next to _tvfrog_common.php, then
//      curl -s -X POST -H "X-Auth-Token: <token>" https://<host>/tvfrog/admin/api/strip_fake_watch_dates.php
//      curl -s -X POST -H "X-Auth-Token: <token>" -d '{"apply":true}' https://<host>/tvfrog/admin/api/strip_fake_watch_dates.php
//    It runs under the same lock as ops.php/data_handler.php and copies the file to
//    data/backups/app_data-pre-strip-<UTC time>.json before writing. Delete the script from the server afterwards.
// B) On a downloaded copy:  php strip_fake_watch_dates.php path/to/app_data.json [--apply]
//    (writes path/to/app_data.pre-strip-<UTC time>.json first).

function strip_report($before, $after, $changed, $applied, $backup) {
    $count = function ($d) {
        $r = ['dates' => 0, 'timestamps' => 0, 'true' => 0, 'other' => 0, 'legacyArrays' => 0];
        foreach (($d->watchedEpisodes ?? []) as $marks) {
            if (is_array($marks)) { $r['legacyArrays']++; continue; }
            if (!is_object($marks)) continue;
            foreach (get_object_vars($marks) as $v) {
                if ($v === true) $r['true']++;
                elseif (is_string($v) && preg_match('/^\d{4}-\d{2}-\d{2}$/', $v)) $r['dates']++;
                elseif (is_string($v)) $r['timestamps']++;
                else $r['other']++;
            }
        }
        return $r;
    };
    return ['success' => true, 'applied' => $applied, 'changed' => $changed, 'before' => $count($before),
            'after' => $count($after), 'backup' => $backup];
}

if (PHP_SAPI === 'cli') {
    if (!defined('TVF_API_DIR')) define('TVF_API_DIR', __DIR__);
    require_once file_exists(__DIR__ . '/_tvfrog_common.php') ? __DIR__ . '/_tvfrog_common.php' : __DIR__ . '/../admin/api/_tvfrog_common.php';
    $path = $argv[1] ?? '';
    $apply = in_array('--apply', $argv, true);
    if ($path === '' || !is_file($path)) { fwrite(STDERR, "usage: php strip_fake_watch_dates.php app_data.json [--apply]\n"); exit(2); }
    $raw = file_get_contents($path);
    $doc = json_decode($raw);
    if (!is_object($doc)) { fwrite(STDERR, "not a TVfrog data file\n"); exit(1); }
    [$next, $changed] = tvf_strip_fake_dates(json_decode($raw));
    $backup = null;
    if ($apply && $changed > 0) {
        $backup = preg_replace('/\.json$/', '', $path) . '.pre-strip-' . gmdate('Ymd-His') . '.json';
        if (file_put_contents($backup, $raw) === false) { fwrite(STDERR, "backup failed, nothing changed\n"); exit(1); }
        if (file_put_contents($path, tvf_encode($next)) === false) { fwrite(STDERR, "write failed (backup at $backup)\n"); exit(1); }
    }
    echo json_encode(strip_report($doc, $next, $changed, $apply && $changed > 0, $backup), JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES), "\n";
    exit(0);
}

require __DIR__ . '/_tvfrog_common.php';
header('Content-Type: application/json');
tvf_require_auth();
if ($_SERVER['REQUEST_METHOD'] !== 'POST') tvf_fail(405, 'POST to run (dry run unless {"apply":true}).');
$body = json_decode(file_get_contents('php://input'), true);
$apply = is_array($body) && ($body['apply'] ?? false) === true;

$lock = tvf_lock();
$raw = tvf_read_raw();
if ($raw === null) { tvf_unlock($lock); tvf_fail(404, 'No data file.'); }
$doc = json_decode($raw);
if (!is_object($doc)) { tvf_unlock($lock); tvf_fail(500, 'The data file is damaged; nothing was changed.'); }
[$next, $changed] = tvf_strip_fake_dates(json_decode($raw));
$backup = null;
if ($apply && $changed > 0) {
    if (!is_dir(TVF_BACKUP_DIR)) @mkdir(TVF_BACKUP_DIR, 0755, true);
    $backup = TVF_BACKUP_DIR . '/app_data-pre-strip-' . gmdate('Ymd-His') . '.json';
    if (file_put_contents($backup, $raw) === false) { tvf_unlock($lock); tvf_fail(500, 'Backup failed; nothing was changed.'); }
    if (!tvf_write_raw(tvf_encode($next))) { tvf_unlock($lock); tvf_fail(500, 'Write failed; the backup is in data/backups.'); }
    $backup = 'data/backups/' . basename($backup);
}
tvf_unlock($lock);
tvf_json(200, strip_report($doc, $next, $changed, $apply && $changed > 0, $backup));

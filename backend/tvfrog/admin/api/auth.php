<?php
// TVfrog login, patched for nowfrog (replaces the 2026-11-07 version; same URL and answers for the web app).
// Changes, all backward compatible:
//  - The password hash is read from admin/api/.password_hash (denied by admin/api/.htaccess) instead of being
//    written in this file, so the source holds no secret (the old file also had a password hint in a comment).
//  - login accepts an optional "deviceName", stored next to the token hash (shown to nobody, for housekeeping).
//  - New action "logout" {token}: removes that token. New action "devices" (needs X-Auth-Token): lists the stored
//    logins (device name and date, never the hashes).
//  - The ring keeps the 25 newest tokens instead of 10, so phone + browsers + reinstalls do not evict each other.
//  - verify is throttled like a failed login when the token is wrong (0.5 s).

require __DIR__ . '/_tvfrog_common.php';
header('Content-Type: application/json');

define('TVF_PASSWORD_HASH_FILE', __DIR__ . '/.password_hash');
define('TVF_MAX_TOKENS', 25);

function tvf_read_tokens() {
    if (!file_exists(TVF_TOKEN_FILE)) return [];
    $tokens = json_decode(@file_get_contents(TVF_TOKEN_FILE), true);
    return is_array($tokens) ? array_values($tokens) : [];
}

// Read, change and write the token list under one flock, reading and writing through the locked handle itself.
// (A second handle with file_put_contents(LOCK_EX) waits on our own lock forever on Linux: logins hung, 2026-12-09.)
function tvf_update_tokens(callable $change) {
    $fh = @fopen(TVF_TOKEN_FILE, 'c+');
    if (!$fh || !flock($fh, LOCK_EX)) {
        if ($fh) fclose($fh);
        // No lock possible: plain read and write, as the original auth.php did.
        file_put_contents(TVF_TOKEN_FILE, json_encode(array_values($change(tvf_read_tokens()))));
        return;
    }
    $tokens = json_decode((string)stream_get_contents($fh), true);
    $tokens = $change(is_array($tokens) ? array_values($tokens) : []);
    ftruncate($fh, 0);
    rewind($fh);
    fwrite($fh, json_encode(array_values($tokens)));
    fflush($fh);
    flock($fh, LOCK_UN);
    fclose($fh);
}

if ($_SERVER['REQUEST_METHOD'] !== 'POST') tvf_json(405, ['error' => 'Method not allowed']);

$input = json_decode(file_get_contents('php://input'), true);
if (!is_array($input)) $input = [];
$action = $input['action'] ?? '';

if ($action === 'login') {
    $hash = trim((string)@file_get_contents(TVF_PASSWORD_HASH_FILE));
    if ($hash === '') tvf_json(500, ['success' => false, 'message' => 'Login is not configured (missing .password_hash).']);
    $password = $input['password'] ?? '';
    if (!is_string($password) || !password_verify($password, $hash)) {
        sleep(2);
        tvf_json(401, ['success' => false, 'message' => 'Invalid password.']);
    }
    $token = bin2hex(random_bytes(32));
    $device = $input['deviceName'] ?? '';
    $device = is_string($device) ? substr(preg_replace('/[^\p{L}\p{N} ._\'()-]/u', '', $device) ?? '', 0, 60) : '';
    $entry = ['token' => hash('sha256', $token), 'created' => time()];
    if ($device !== '') $entry['device'] = $device;
    tvf_update_tokens(function ($tokens) use ($entry) {
        $tokens[] = $entry;
        return count($tokens) > TVF_MAX_TOKENS ? array_slice($tokens, -TVF_MAX_TOKENS) : $tokens;
    });
    tvf_json(200, ['success' => true, 'token' => $token]);
}

if ($action === 'verify') {
    $valid = tvf_verify_token($input['token'] ?? '');
    if (!$valid) usleep(500000);
    tvf_json(200, ['valid' => $valid]);
}

if ($action === 'logout') {
    $token = $input['token'] ?? '';
    if (!is_string($token) || $token === '') tvf_json(400, ['success' => false, 'message' => 'Missing token.']);
    $hash = hash('sha256', $token);
    tvf_update_tokens(function ($tokens) use ($hash) {
        return array_filter($tokens, function ($t) use ($hash) { return ($t['token'] ?? '') !== $hash; });
    });
    tvf_json(200, ['success' => true]);
}

if ($action === 'devices') {
    tvf_require_auth();
    $list = array_map(function ($t) {
        return ['device' => $t['device'] ?? '', 'created' => isset($t['created']) ? gmdate('Y-m-d\TH:i:s\Z', (int)$t['created']) : null];
    }, tvf_read_tokens());
    tvf_json(200, ['success' => true, 'devices' => $list]);
}

tvf_json(400, ['error' => 'Invalid action']);

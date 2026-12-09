<?php
// auth.php on a real PHP (not WebAssembly, whose flock() never blocks): login, verify and logout must answer
// within seconds. Catches the 2026-12-09 bug: login held flock() on .auth_tokens through one handle and then
// wrote with file_put_contents(LOCK_EX) through a second one, which waits on its own lock forever on Linux.
//   php backend/tvfrog/tests/native_auth_test.php        (needs a PHP binary with the built-in server)

$root = dirname(__DIR__);
$dir = sys_get_temp_dir() . '/tvfrog-auth-' . bin2hex(random_bytes(4));
$api = "$dir/admin/api";
mkdir($api, 0777, true);
mkdir("$dir/data", 0777, true);
foreach (['auth.php', '_tvfrog_common.php'] as $f) copy("$root/admin/api/$f", "$api/$f");
$password = 'pw-for-tests'; // secrets-ok (fake)
file_put_contents("$api/.password_hash", password_hash($password, PASSWORD_DEFAULT));
file_put_contents("$api/.auth_tokens", json_encode([['token' => hash('sha256', 'old-token'), 'created' => 1]]));

$port = 18000 + random_int(0, 999);
$cmd = [PHP_BINARY, '-S', "127.0.0.1:$port", '-t', $dir];
$server = proc_open($cmd, [0 => ['pipe', 'r'], 1 => ['file', "$dir/server.log", 'a'], 2 => ['file', "$dir/server.log", 'a']], $pipes);
for ($i = 0; $i < 50 && !@fsockopen('127.0.0.1', $port); $i++) usleep(100000);

$failures = 0;
function check($ok, $what) {
    global $failures;
    echo ($ok ? 'ok   ' : 'FAIL ') . $what . "\n";
    if (!$ok) $failures++;
}
function post($port, $body) {
    $ctx = stream_context_create(['http' => ['method' => 'POST', 'header' => "Content-Type: application/json\r\n",
        'content' => json_encode($body), 'timeout' => 8, 'ignore_errors' => true]]);
    $started = microtime(true);
    $text = @file_get_contents("http://127.0.0.1:$port/admin/api/auth.php", false, $ctx);
    $status = isset($http_response_header[0]) && preg_match('/ (\d{3})/', $http_response_header[0], $m) ? (int)$m[1] : 0;
    return ['status' => $status, 'json' => $text === false ? null : json_decode($text, true), 'secs' => microtime(true) - $started];
}

$r = post($port, ['action' => 'login', 'password' => $password, 'deviceName' => 'nowfrog (iPhone)']);
check($r['status'] === 200 && ($r['json']['success'] ?? false) === true && strlen($r['json']['token'] ?? '') === 64,
      sprintf('login with the right password answers 200 with a token (%.1f s, status %d)', $r['secs'], $r['status']));
$token = $r['json']['token'] ?? '';
$stored = json_decode((string)@file_get_contents("$api/.auth_tokens"), true);
check(is_array($stored) && count($stored) === 2 && ($stored[1]['device'] ?? '') === 'nowfrog (iPhone)'
      && ($stored[1]['token'] ?? '') === hash('sha256', $token) && ($stored[0]['token'] ?? '') === hash('sha256', 'old-token'),
      'the new token is stored after the old one, with the device name');

if ($token !== '') {
    $r = post($port, ['action' => 'verify', 'token' => $token]);
    check(($r['json']['valid'] ?? null) === true, 'the new token verifies');
    $r = post($port, ['action' => 'logout', 'token' => $token]);
    check($r['status'] === 200 && ($r['json']['success'] ?? false) === true,
          sprintf('logout answers 200 (%.1f s, status %d)', $r['secs'], $r['status']));
    $stored = json_decode((string)@file_get_contents("$api/.auth_tokens"), true);
    check(is_array($stored) && count($stored) === 1 && ($stored[0]['token'] ?? '') === hash('sha256', 'old-token'),
          'logout removes only that token');
}

$r = post($port, ['action' => 'login', 'password' => 'wrong', 'deviceName' => 'x']);
check($r['status'] === 401 && ($r['json']['success'] ?? null) === false, 'a wrong password is 401');

proc_terminate($server, 9);
proc_close($server);
foreach (array_merge(glob("$api/{,.}*", GLOB_BRACE) ?: [], glob("$dir/{,.}*", GLOB_BRACE) ?: []) as $f) if (is_file($f)) @unlink($f);
@rmdir($api); @rmdir("$dir/admin"); @rmdir("$dir/data"); @rmdir($dir);

echo $failures === 0 ? "ALL PASSED\n" : "$failures FAILED\n";
exit($failures === 0 ? 0 : 1);

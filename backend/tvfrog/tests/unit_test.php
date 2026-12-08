<?php
// Unit tests of the shared TVfrog bridge functions. Run by run-tests.mjs (php-wasm) or `php unit_test.php`.
if (!defined('TVF_API_DIR')) define('TVF_API_DIR', sys_get_temp_dir());
if (!defined('TVF_DATA_DIR')) define('TVF_DATA_DIR', sys_get_temp_dir() . '/tvf-unit-' . getmypid());
require_once __DIR__ . '/../admin/api/_tvfrog_common.php';

$failures = 0;
function check($cond, $what) {
    global $failures;
    if ($cond) { echo "ok   $what\n"; } else { echo "FAIL $what\n"; $failures++; }
}

$raw = '{"userLists":{"Watchlist":[64501],"Seen":[4,169,"al-1111"],"Favourites":[169]},"followedShows":[64501,"al-1401"],'
     . '"watchedEpisodes":{"4":{"1-1":"2017-07-30","1-2":true,"1-3":"2026-12-09T21:14:05Z"},"al-1111":["1-1","1-2"]},'
     . '"showData":{"4":{"id":4,"name":"Example","cast":[],"added_date":"2026-01-02","extra":{"x":1}},"9":{"id":9,"name":"Orphan"}}}';
$now = strtotime('2026-12-10T12:00:00Z');

// validate
check(tvf_validate_document(json_decode($raw)) === null, 'a real file is valid');
check(tvf_validate_document(json_decode('null')) !== null, 'null is refused');
check(tvf_validate_document(json_decode('[]')) !== null, 'an array is refused');
check(tvf_validate_document(json_decode('{"userLists":{},"followedShows":[],"watchedEpisodes":{}}')) !== null, 'missing showData is refused');
check(tvf_validate_document(json_decode('{"userLists":{"A":[{"x":1}]},"followedShows":[],"watchedEpisodes":{},"showData":{}}')) !== null, 'bad ids are refused');

// shrink guard
$big = json_decode($raw);
for ($i = 0; $i < 20; $i++) { $big->showData->{"x$i"} = (object)['id' => $i]; }
$empty = json_decode(tvf_default_raw());
check(tvf_shrink_check($big, $empty) !== null, 'wiping the file is refused');
check(tvf_shrink_check($big, $big) === null, 'an equal file passes');
check(tvf_shrink_check(json_decode($raw), $empty) === null, 'a tiny file may be emptied');

// etag
check(tvf_etag_matches('"abc-gzip"', '"abc"'), 'etag with -gzip matches');
check(tvf_etag_matches('W/"abc"', '"abc"'), 'weak etag matches');
check(!tvf_etag_matches('"abd"', '"abc"'), 'other etag does not match');

// ops
$d = tvf_normalize(json_decode($raw));
$ops = json_decode('[{"type":"watch","showId":4,"episodes":["1-1","2-1"],"at":"2026-12-10T08:00:00Z"},
  {"type":"watch","showId":"al-1111","episodes":["1-3"],"at":null},
  {"type":"follow","showId":4},{"type":"follow","showId":"64501"},
  {"type":"listAdd","list":"Later","showId":7},{"type":"listRemove","list":"Seen","showId":"169"},
  {"type":"upsertShow","showId":4,"show":{"id":4,"name":"Renamed","added_date":"2030-01-01"}},
  {"type":"upsertShow","showId":8,"show":{"id":8,"name":"New"}},
  {"type":"pruneShow","showId":9},{"type":"pruneShow","showId":4}]');
[$n, $err] = tvf_apply_batch($d, $ops, $now);
check($err === null, 'batch applies');
check($n->watchedEpisodes->{'4'}->{'1-1'} === '2017-07-30', 'watch keeps an existing value');
check($n->watchedEpisodes->{'4'}->{'2-1'} === '2026-12-10T08:00:00Z', 'watch stores the time');
check($n->watchedEpisodes->{'al-1111'}->{'1-3'} === true && $n->watchedEpisodes->{'al-1111'}->{'1-1'} === true, 'legacy array becomes object, null at is true');
check($n->followedShows === [64501, 'al-1401', 4], 'follow is a set and keeps id types');
check($n->userLists->Later === [7], 'listAdd creates the list');
check($n->userLists->Seen === [4, 'al-1111'], 'listRemove matches "169" with 169');
check($n->showData->{'4'}->name === 'Renamed' && $n->showData->{'4'}->added_date === '2026-01-02', 'upsert keeps the first added_date');
check(isset($n->showData->{'4'}->extra), 'upsert keeps unknown fields');
check($n->showData->{'8'}->added_date === '2026-12-10', 'new show gets today');
check(!isset($n->showData->{'9'}) && isset($n->showData->{'4'}), 'prune removes only orphans');
$enc = tvf_encode($n);
check(strpos($enc, '"Seen":[4,"al-1111"]') !== false, 'numbers stay numbers in the file');
check(strpos(tvf_encode(tvf_normalize(json_decode(tvf_default_raw()))), '"userLists":{}') !== false, 'empty objects stay objects');

[$x, $err] = tvf_apply_batch($d, json_decode('[{"type":"follow","showId":5},{"type":"listDelete","list":"Seen"}]'), $now);
check($x === null && strpos($err, 'Protected list.') !== false, 'Seen cannot be deleted and the batch is all-or-nothing');
check(!in_array(5, $d->followedShows, true), 'nothing applied from a refused batch');
[$x, $err] = tvf_apply_batch($d, json_decode('[{"type":"watch","showId":"../etc","episodes":["1-1"],"at":null}]'), $now);
check($x === null, 'bad show id refused');
[$x, $err] = tvf_apply_batch($d, json_decode('[{"type":"watch","showId":4,"episodes":["1-1"],"at":"2099-01-01T00:00:00Z"}]'), $now);
check($x !== null, 'future time accepted...');
[$x2, ] = tvf_apply_batch($d, json_decode('[{"type":"watch","showId":4,"episodes":["5-5"],"at":"2099-01-01T00:00:00Z"}]'), $now);
check($x2->watchedEpisodes->{'4'}->{'5-5'} === '2026-12-10T12:00:00Z', '...but clamped to now');
[$x, $err] = tvf_apply_batch($d, json_decode('[{"type":"unwatch","showId":"al-1111","episodes":["1-1","1-2"]}]'), $now);
check(!isset($x->watchedEpisodes->{'al-1111'}), 'unwatching everything removes the show entry');

// migration
[$m, $changed] = tvf_strip_fake_dates(json_decode($raw));
check($changed === 3, 'migration changes the day date and the 2 legacy keys');
check($m->watchedEpisodes->{'4'}->{'1-1'} === true, 'day-only date becomes true');
check($m->watchedEpisodes->{'4'}->{'1-3'} === '2026-12-09T21:14:05Z', 'real timestamps stay');
[$m2, $changed2] = tvf_strip_fake_dates($m);
check($changed2 === 0, 'migration is idempotent');

echo $failures === 0 ? "ALL PASSED\n" : "$failures FAILED\n";

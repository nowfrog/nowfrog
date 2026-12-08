<?php
// Shared helpers: config outside public_html, write lock, atomic saves, tokens (see lib.php)
require_once __DIR__ . '/lib.php';
nm_session_start();
header('Content-Type: application/json');

// Secrets are no longer inline: they come from the private config file (DEPLOY.md, step 2).
$nmConfig = nm_config();
$apiKey = $nmConfig['tmdb_api_key'];
$adminPassword = $nmConfig['admin_password_hash'];

$listeDir = __DIR__ . '/../liste';
$screenshotsBaseDir = __DIR__ . '/../screenshots';

if ($_SERVER['REQUEST_METHOD'] !== 'POST') {
    http_response_code(405);
    echo json_encode(['error' => 'Method not allowed']);
    exit;
}

// CSRF: cookie (session) requests must come from this site. Bearer-token requests are exempt.
if (nm_bearer_payload() === null) {
    nm_csrf_guard();
}

// Public endpoints (no auth needed)
$preAction = isset($_POST['action']) ? strtolower(trim($_POST['action'])) : '';

// Auth status check
if ($preAction === 'auth_status') {
    // Sessions older than 7 days count as logged out; Bearer tokens are accepted too
    echo json_encode(['authenticated' => nm_is_admin()]);
    exit;
}

// Login with session
if ($preAction === 'login') {
    nm_login_throttle_check(); // 429 after 10 failures in 15 minutes
    $password = isset($_POST['password']) ? $_POST['password'] : '';
    if (is_string($password) && $password !== '' && password_verify($password, $adminPassword)) {
        session_regenerate_id(true);
        $_SESSION['admin'] = true;
        $_SESSION['login_time'] = time();
        nm_login_clear();
        echo json_encode(['status' => 'ok']);
    } else {
        nm_login_record_failure();
        sleep(2); // Rate limit brute force
        http_response_code(401);
        echo json_encode(['error' => 'Password errata']);
    }
    exit;
}

// Logout
if ($preAction === 'logout') {
    session_destroy();
    echo json_encode(['status' => 'ok']);
    exit;
}

// Cross-list map (public, read-only)
if ($preAction === 'get_cross_list_map') {
    $manifestPath = $listeDir . '/manifest.json';
    $manifest = [];
    if (file_exists($manifestPath)) {
        $raw = json_decode(file_get_contents($manifestPath), true);
        if (is_array($raw)) {
            $manifest = array_map(function($item) {
                return is_string($item) ? $item : ($item['slug'] ?? '');
            }, $raw);
        }
    }
    $map = [];
    foreach ($manifest as $slug) {
        $fp = $listeDir . '/' . $slug . '.json';
        if (file_exists($fp)) {
            $data = json_decode(file_get_contents($fp), true);
            if (is_array($data)) {
                foreach ($data as $id => $m) {
                    $map[(string)$id][] = $slug;
                }
            }
        }
    }
    echo json_encode(['status' => 'ok', 'map' => $map]);
    exit;
}

// All other actions require session auth (or a Bearer token from admin/api.php)
// Support both session auth and legacy password auth (backward compat)
if (!nm_is_admin()) {
    $password = isset($_POST['password']) ? $_POST['password'] : '';
    if (is_string($password) && $password !== '') {
        nm_login_throttle_check();
    }
    if (is_string($password) && $password !== '' && password_verify($password, $adminPassword)) {
        $_SESSION['admin'] = true;
        $_SESSION['login_time'] = time();
        nm_login_clear();
    } else {
        if (is_string($password) && $password !== '') {
            nm_login_record_failure();
            sleep(2);
        }
        http_response_code(401);
        echo json_encode(['error' => 'Unauthorized']);
        exit;
    }
}

$action = isset($_POST['action']) ? strtolower(trim($_POST['action'])) : '';

$listSlug = '';
if (isset($_POST['list_name']) && trim($_POST['list_name']) !== '') {
    $rawName = strtolower(trim($_POST['list_name']));
    $listSlug = preg_replace('/[^a-z0-9_]/', '', preg_replace('/\s+/', '_', $rawName));
} elseif (isset($_POST['list_slug'])) {
    $listSlug = strtolower(trim($_POST['list_slug']));
    $listSlug = preg_replace('/[^a-z0-9_-]/', '', $listSlug);
}

$imdbUrl = isset($_POST['imdb_url']) ? trim($_POST['imdb_url']) : '';
$rating = isset($_POST['rating']) ? trim($_POST['rating']) : '';

if ($listSlug === '' && $action !== 'update_description') {
    echo json_encode(['error' => 'Parametro list_name o list_slug mancante']);
    exit;
}

// "manifest" would overwrite liste/manifest.json
if ($listSlug === 'manifest') {
    echo json_encode(['error' => 'Nome lista non valido']);
    exit;
}

// --- Funzioni Helper ---

function httpGet(string $url): ?string {
    // curl, then file_get_contents, both with TLS verification ON (lib.php). Body only on HTTP 200.
    $res = nm_http_get($url);
    return ($res['status'] === 200 && $res['body'] !== null) ? $res['body'] : null;
}

function imdbToTmdb(string $imdbId, string $apiKey): ?int {
    $url = "https://api.themoviedb.org/3/find/{$imdbId}?api_key={$apiKey}&external_source=imdb_id";
    $resp = httpGet($url);
    if ($resp === null) return null;
    $data = json_decode($resp, true);
    return !empty($data['movie_results'][0]['id']) ? (int) $data['movie_results'][0]['id'] : null;
}

function fetchMovieData(int $tmdbId, string $apiKey): ?array {
    // Same TMDB call and same reduction (directors, top-10 cast, no credits) as before: see nm_fetch_movie()
    return nm_fetch_movie($tmdbId);
}

function getListFilePath(string $listSlug, string $listeDir): string {
    return rtrim($listeDir, '/')."/{$listSlug}.json";
}

function loadList(string $filePath): array {
    // Missing file / [] / {} = empty list; a damaged file stops the request instead of being overwritten
    return nm_read_list_file($filePath);
}

function saveList(string $filePath, array $data): void {
    // Atomic (temp file + rename), previous version kept as .bak, empty list saved as {}
    nm_save_list_file($filePath, $data);
}

// Manifest: array di oggetti {slug, name?, description, color, protected?}
function loadManifest(string $listeDir): array {
    // Supporta sia il vecchio formato (array di stringhe) sia il nuovo (oggetti)
    return nm_load_manifest();
}

function saveManifest(string $listeDir, array $manifest): void {
    // Keeps "name" (it used to be dropped), atomic write
    nm_save_manifest($manifest);
}

function randomListColor(): string {
    return nm_random_list_color();
}

// Sync rating and screenshots for a movie across ALL lists
function syncMovieAcrossLists(int $tmdbId, string $listeDir, string $sourceSlug): void {
    $manifest = loadManifest($listeDir);
    $sourceFile = getListFilePath($sourceSlug, $listeDir);
    $sourceList = loadList($sourceFile);
    if (!isset($sourceList[$tmdbId])) return;

    $sourceMovie = $sourceList[$tmdbId];
    $rating = isset($sourceMovie['your-rating']) ? nm_normalize_rating($sourceMovie['your-rating']) : null;
    $screenshots = isset($sourceMovie['screenshots']) ? $sourceMovie['screenshots'] : [];

    foreach ($manifest as $entry) {
        if ($entry['slug'] === $sourceSlug) continue;
        $filePath = getListFilePath($entry['slug'], $listeDir);
        $list = loadList($filePath);
        if (isset($list[$tmdbId])) {
            $changed = false;
            // Sync rating
            if ($rating !== null) {
                $list[$tmdbId]['your-rating'] = $rating;
                $changed = true;
            }
            // Merge screenshots (union)
            $existingSs = isset($list[$tmdbId]['screenshots']) ? $list[$tmdbId]['screenshots'] : [];
            $merged = array_values(array_unique(array_merge($existingSs, $screenshots)));
            if ($merged !== $existingSs) {
                $list[$tmdbId]['screenshots'] = $merged;
                $changed = true;
            }
            if ($changed) {
                saveList($filePath, $list);
            }
        }
    }
}

// Also collect screenshots/rating from OTHER lists into the source
function collectFromOtherLists(int $tmdbId, string $listeDir, string $sourceSlug): array {
    $manifest = loadManifest($listeDir);
    $allScreenshots = [];
    $rating = null;

    foreach ($manifest as $entry) {
        if ($entry['slug'] === $sourceSlug) continue;
        $filePath = getListFilePath($entry['slug'], $listeDir);
        $list = loadList($filePath);
        if (isset($list[$tmdbId])) {
            if ($rating === null && isset($list[$tmdbId]['your-rating'])) {
                $rating = nm_normalize_rating($list[$tmdbId]['your-rating']);
            }
            if (isset($list[$tmdbId]['screenshots'])) {
                $allScreenshots = array_merge($allScreenshots, $list[$tmdbId]['screenshots']);
            }
        }
    }
    return ['rating' => $rating, 'screenshots' => array_values(array_unique($allScreenshots))];
}

function getTmdbIdFromParams($imdbUrl, $apiKey) {
    if ($imdbUrl === '') return ['error' => 'Parametro imdb_url mancante'];

    if (preg_match('/^tmdb:(\d+)$/', $imdbUrl, $matches)) {
        return (int) $matches[1];
    }

    $imdbId = '';
    if (preg_match('/tt\d+/', $imdbUrl, $matches)) $imdbId = $matches[0];
    if ($imdbId === '') return ['error' => 'ID IMDb non valido o non trovato nel link'];

    $tmdbId = imdbToTmdb($imdbId, $apiKey);
    if (!$tmdbId) return ['error' => 'Impossibile convertire l\'ID IMDb in ID TMDb'];

    return $tmdbId;
}

// --- Switch Azioni ---

switch ($action) {
    case 'create':
        nm_lock_acquire(); // held until the end of the request
        $filePath = getListFilePath($listSlug, $listeDir);
        if (!file_exists($filePath)) {
            saveList($filePath, []); // written as {}
            $manifest = loadManifest($listeDir);
            $found = false;
            foreach ($manifest as $entry) {
                if ($entry['slug'] === $listSlug) { $found = true; break; }
            }
            if (!$found) {
                // Optional colour (#rrggbb) and display name; random palette colour instead of grey
                $color = (isset($_POST['color']) && is_string($_POST['color'])) ? strtolower(trim($_POST['color'])) : '';
                if (!nm_valid_color($color)) $color = randomListColor();
                $displayName = (isset($_POST['list_display_name']) && is_string($_POST['list_display_name'])) ? trim($_POST['list_display_name']) : '';
                $newEntry = ['slug' => $listSlug, 'description' => '', 'color' => $color];
                if ($displayName !== '') $newEntry['name'] = $displayName;
                $manifest[] = $newEntry;
                saveManifest($listeDir, $manifest);
            }
            echo json_encode(['status' => 'created', 'list_slug' => $listSlug]);
        } else {
            echo json_encode(['status' => 'exists', 'list_slug' => $listSlug]);
        }
        break;

    case 'delete':
        // Protect special lists
        if (in_array($listSlug, ['favourites', 'watchlist'])) {
            echo json_encode(['error' => 'This list cannot be deleted']);
            break;
        }
        nm_lock_acquire();
        $filePath = getListFilePath($listSlug, $listeDir);
        if (file_exists($filePath)) {
            nm_retire_file($filePath); // renamed to <slug>.json.bak instead of a plain unlink
            $manifest = loadManifest($listeDir);
            $manifest = array_filter($manifest, function ($entry) use ($listSlug) {
                return $entry['slug'] !== $listSlug;
            });
            saveManifest($listeDir, $manifest);
            echo json_encode(['status' => 'deleted', 'list_slug' => $listSlug]);
        } else {
            echo json_encode(['error' => 'List not found']);
        }
        break;

    case 'update_description':
        $description = isset($_POST['description']) ? trim($_POST['description']) : '';
        nm_lock_acquire();
        $manifest = loadManifest($listeDir);
        $updated = false;
        foreach ($manifest as &$entry) {
            if ($entry['slug'] === $listSlug) {
                $entry['description'] = $description;
                $updated = true;
                break;
            }
        }
        unset($entry);
        if ($updated) {
            saveManifest($listeDir, $manifest);
            echo json_encode(['status' => 'description_updated', 'list_slug' => $listSlug]);
        } else {
            echo json_encode(['error' => 'Lista non trovata nel manifest']);
        }
        break;

    case 'add':
        $tmdbId = getTmdbIdFromParams($imdbUrl, $apiKey);
        if (is_array($tmdbId)) { echo json_encode($tmdbId); exit; }

        // Optional added_date (YYYY-MM-DD), e.g. to log a watch on a past day
        $addedDateParam = (isset($_POST['added_date']) && is_string($_POST['added_date'])) ? trim($_POST['added_date']) : '';
        if ($addedDateParam !== '' && !nm_valid_date($addedDateParam)) {
            echo json_encode(['error' => 'Data non valida (formato YYYY-MM-DD)']);
            exit;
        }

        // Screenshots: only real images (jpg, jpeg, png, heic, heif, webp), max 25 MB each.
        // Checked before anything is written (it used to accept any file, e.g. .php).
        foreach (nm_collect_uploads('screenshots') as $upload) {
            if ($upload['error'] !== UPLOAD_ERR_OK) continue; // skipped below, as before
            if ($upload['size'] > 25 * 1024 * 1024 || !nm_is_allowed_image($upload['tmp_name'], $upload['name'])) {
                echo json_encode(['error' => 'File non consentito (solo immagini jpg, png, heic, webp, max 25 MB): ' . $upload['name']]);
                exit;
            }
        }

        $movie = fetchMovieData($tmdbId, $apiKey);
        if (!$movie) { echo json_encode(['error' => 'Cannot fetch TMDb details']); exit; }

        nm_lock_acquire(); // after the TMDB call, held until the end of the request

        // Collect existing data from this list
        $filePath = getListFilePath($listSlug, $listeDir);
        $list = loadList($filePath);

        // Collect rating/screenshots from OTHER lists
        $otherData = collectFromOtherLists($movie['id'], $listeDir, $listSlug);

        // Rating priority: user input > current list > other lists (stored normalized: "7", "7.5")
        $givenRating = nm_normalize_rating($rating);
        $currentRating = isset($list[$movie['id']]['your-rating']) ? nm_normalize_rating($list[$movie['id']]['your-rating']) : null;
        if ($givenRating !== null) {
            $movie['your-rating'] = $givenRating;
        } elseif ($currentRating !== null) {
            $movie['your-rating'] = $currentRating;
        } elseif ($otherData['rating'] !== null) {
            $movie['your-rating'] = $otherData['rating'];
        }

        // Merge screenshots: this list + other lists
        $existingScreenshots = [];
        if (isset($list[$movie['id']]) && isset($list[$movie['id']]['screenshots'])) {
            $existingScreenshots = $list[$movie['id']]['screenshots'];
        }
        $existingScreenshots = array_values(array_unique(array_merge($existingScreenshots, $otherData['screenshots'])));

        // Upload new screenshots
        $newScreenshots = [];
        if (isset($_FILES['screenshots']) && !empty($_FILES['screenshots']['name'][0])) {
            $movieDirName = (string)$movie['id'];
            $targetDir = $screenshotsBaseDir . '/' . $movieDirName . '/';

            if (!is_dir($targetDir)) {
                mkdir($targetDir, 0755, true);
            }

            $fileCount = count($_FILES['screenshots']['name']);
            for ($i = 0; $i < $fileCount; $i++) {
                if ($_FILES['screenshots']['error'][$i] === UPLOAD_ERR_OK) {
                    $tmpName = $_FILES['screenshots']['tmp_name'][$i];
                    // Same checks as api.php: image extension allowlist + content check (validated above too)
                    if (!nm_is_allowed_image($tmpName, $_FILES['screenshots']['name'][$i])) continue;
                    $safeName = nm_safe_upload_name($_FILES['screenshots']['name'][$i]);
                    $finalName = uniqid() . '_' . $safeName;
                    $destination = $targetDir . $finalName;

                    if (move_uploaded_file($tmpName, $destination)) {
                        $newScreenshots[] = "screenshots/{$movieDirName}/{$finalName}";
                    }
                }
            }
        }

        $allScreenshots = array_values(array_unique(array_merge($existingScreenshots, $newScreenshots)));
        if (!empty($allScreenshots)) {
            $movie['screenshots'] = $allScreenshots;
        }

        // Add added_date if new to this list (or the one given)
        if ($addedDateParam !== '') {
            $movie['added_date'] = $addedDateParam;
        } elseif (!isset($list[$movie['id']])) {
            $movie['added_date'] = date('Y-m-d');
        } else {
            // Preserve existing added_date
            if (isset($list[$movie['id']]['added_date'])) {
                $movie['added_date'] = $list[$movie['id']]['added_date'];
            }
        }

        $list[$movie['id']] = $movie;
        saveList($filePath, $list);

        // Sync rating and screenshots to all other lists that have this movie
        syncMovieAcrossLists($movie['id'], $listeDir, $listSlug);

        $manifest = loadManifest($listeDir);
        $found = false;
        foreach ($manifest as $entry) {
            if ($entry['slug'] === $listSlug) { $found = true; break; }
        }
        if (!$found) {
            $manifest[] = ['slug' => $listSlug, 'description' => ''];
            saveManifest($listeDir, $manifest);
        }

        echo json_encode([
            'status' => 'added',
            'tmdb_id' => $tmdbId,
            'screenshots_uploaded' => count($newScreenshots),
            'total_screenshots' => isset($movie['screenshots']) ? count($movie['screenshots']) : 0
        ]);
        break;

    case 'remove':
        $tmdbId = null;
        if (isset($_POST['tmdb_id']) && trim($_POST['tmdb_id']) !== '') {
            $tmdbId = (int) trim($_POST['tmdb_id']);
        } else {
            $tmdbId = getTmdbIdFromParams($imdbUrl, $apiKey);
            if (is_array($tmdbId)) { echo json_encode($tmdbId); exit; }
        }

        nm_lock_acquire();
        $filePath = getListFilePath($listSlug, $listeDir);
        $list = loadList($filePath);

        if (isset($list[$tmdbId])) {
            unset($list[$tmdbId]);
            saveList($filePath, $list);
            echo json_encode(['status' => 'removed', 'tmdb_id' => $tmdbId]);
        } else {
            echo json_encode(['error' => 'Film non presente nella lista', 'tmdb_id' => $tmdbId]);
        }
        break;

    case 'get_movie_details':
        $tmdbId = getTmdbIdFromParams($imdbUrl, $apiKey);
        if (is_array($tmdbId)) { echo json_encode($tmdbId); exit; }

        $filePath = getListFilePath($listSlug, $listeDir);
        $list = loadList($filePath);

        if (isset($list[$tmdbId])) {
            $movie = $list[$tmdbId];
            echo json_encode([
                'status' => 'found',
                'title' => $movie['original_title'],
                'rating' => isset($movie['your-rating']) ? $movie['your-rating'] : null,
                'screenshots' => isset($movie['screenshots']) ? $movie['screenshots'] : []
            ]);
        } else {
            echo json_encode(['status' => 'not_found']);
        }
        break;

    case 'delete_single_screenshot':
        $tmdbId = getTmdbIdFromParams($imdbUrl, $apiKey);
        if (is_array($tmdbId)) { echo json_encode($tmdbId); exit; }

        $screenshotPath = isset($_POST['screenshot_path']) ? trim($_POST['screenshot_path']) : '';
        if (!$screenshotPath) {
            echo json_encode(['error' => 'Percorso screenshot mancante']);
            exit;
        }

        nm_lock_acquire();
        $filePath = getListFilePath($listSlug, $listeDir);
        $list = loadList($filePath);

        if (isset($list[$tmdbId])) {
            // Remove the path from EVERY list containing the film (it used to touch only this
            // list, leaving dangling paths that the next "add" merged back).
            $slugsToCheck = [$listSlug];
            foreach (loadManifest($listeDir) as $entry) {
                if ($entry['slug'] !== $listSlug) $slugsToCheck[] = $entry['slug'];
            }
            $foundSomewhere = false;
            $remaining = 0;
            foreach ($slugsToCheck as $slug) {
                $fp = getListFilePath($slug, $listeDir);
                $l = ($slug === $listSlug) ? $list : loadList($fp);
                if (!isset($l[$tmdbId]) || !is_array($l[$tmdbId])) continue;
                $shots = (isset($l[$tmdbId]['screenshots']) && is_array($l[$tmdbId]['screenshots'])) ? $l[$tmdbId]['screenshots'] : [];
                if (in_array($screenshotPath, $shots, true)) {
                    $foundSomewhere = true;
                    $shots = array_values(array_filter($shots, function($s) use ($screenshotPath) {
                        return $s !== $screenshotPath;
                    }));
                    $l[$tmdbId]['screenshots'] = $shots;
                    saveList($fp, $l);
                }
                if ($slug === $listSlug) $remaining = count($shots);
            }
            if ($foundSomewhere) {
                // File + cached thumbnails; only paths of the form screenshots/<id>/<name>
                nm_delete_screenshot_file($screenshotPath);
                echo json_encode(['status' => 'screenshot_deleted', 'remaining' => $remaining]);
            } else {
                echo json_encode(['error' => 'Screenshot non trovato nei dati del film']);
            }
        } else {
            echo json_encode(['error' => 'Film non trovato nella lista']);
        }
        break;

    case 'get_global_movie_info':
        $tmdbId = getTmdbIdFromParams($imdbUrl, $apiKey);
        if (is_array($tmdbId)) { echo json_encode($tmdbId); exit; }

        $manifest = loadManifest($listeDir);
        $foundRating = null;
        $foundTitle = null;
        $foundScreenshots = [];
        $foundInLists = [];

        foreach ($manifest as $entry) {
            $fp = getListFilePath($entry['slug'], $listeDir);
            $list = loadList($fp);
            if (isset($list[$tmdbId])) {
                $m = $list[$tmdbId];
                $foundInLists[] = $entry['slug'];
                if ($foundTitle === null && isset($m['original_title'])) $foundTitle = $m['original_title'];
                if ($foundRating === null && isset($m['your-rating']) && $m['your-rating'] !== '' && $m['your-rating'] !== '-') {
                    $foundRating = $m['your-rating'];
                }
                if (isset($m['screenshots'])) {
                    $foundScreenshots = array_values(array_unique(array_merge($foundScreenshots, $m['screenshots'])));
                }
            }
        }

        if (!empty($foundInLists)) {
            echo json_encode([
                'status' => 'found',
                'title' => $foundTitle,
                'rating' => $foundRating,
                'screenshots' => $foundScreenshots,
                'lists' => $foundInLists
            ]);
        } else {
            echo json_encode(['status' => 'not_found']);
        }
        break;

    case 'get_movies_with_screenshots':
        $filePath = getListFilePath($listSlug, $listeDir);
        $list = loadList($filePath);

        $movies = [];
        foreach ($list as $id => $movie) {
            $ssCount = isset($movie['screenshots']) ? count($movie['screenshots']) : 0;
            if ($ssCount > 0) {
                $movies[] = [
                    'id' => $id,
                    'title' => isset($movie['original_title']) ? $movie['original_title'] : 'Unknown',
                    'year' => isset($movie['release_date']) ? substr($movie['release_date'], 0, 4) : '',
                    'screenshot_count' => $ssCount
                ];
            }
        }
        usort($movies, function($a, $b) {
            return strcasecmp($a['title'], $b['title']);
        });

        echo json_encode(['status' => 'ok', 'movies' => $movies]);
        break;

    case 'get_list_movies':
        $filePath = getListFilePath($listSlug, $listeDir);
        $list = loadList($filePath);

        $movies = [];
        foreach ($list as $id => $movie) {
            $movies[] = [
                'id' => $id,
                'title' => isset($movie['original_title']) ? $movie['original_title'] : 'Titolo sconosciuto',
                'year' => isset($movie['release_date']) ? substr($movie['release_date'], 0, 4) : ''
            ];
        }
        usort($movies, function($a, $b) {
            return strcasecmp($a['title'], $b['title']);
        });

        echo json_encode(['status' => 'ok', 'movies' => $movies]);
        break;

    case 'search_movies':
        $query = isset($_POST['query']) ? trim($_POST['query']) : '';
        if ($query === '') {
            echo json_encode(['error' => 'Query di ricerca mancante']);
            exit;
        }

        $searchUrl = "https://api.themoviedb.org/3/search/movie?api_key={$apiKey}&query=" . urlencode($query) . "&language=it-IT&page=1";
        $resp = httpGet($searchUrl);

        if ($resp === null) {
            echo json_encode(['error' => 'Errore nella ricerca TMDB']);
            exit;
        }

        $data = json_decode($resp, true);
        $results = [];

        if (isset($data['results']) && is_array($data['results'])) {
            $limited = array_slice($data['results'], 0, 10);
            foreach ($limited as $movie) {
                $results[] = [
                    'id' => $movie['id'],
                    'title' => $movie['title'],
                    'original_title' => isset($movie['original_title']) ? $movie['original_title'] : $movie['title'],
                    'year' => isset($movie['release_date']) ? substr($movie['release_date'], 0, 4) : '',
                    'poster' => isset($movie['poster_path']) ? 'https://image.tmdb.org/t/p/w92' . $movie['poster_path'] : null
                ];
            }
        }

        echo json_encode(['status' => 'ok', 'results' => $results]);
        break;

    // Returns {movie_id: [list_slug1, list_slug2, ...]} — no auth needed for public display
    case 'get_cross_list_map':
        $manifest = loadManifest($listeDir);
        $map = [];
        foreach ($manifest as $entry) {
            $filePath = getListFilePath($entry['slug'], $listeDir);
            $list = loadList($filePath);
            foreach ($list as $id => $movie) {
                $map[(string)$id][] = $entry['slug'];
            }
        }
        echo json_encode(['status' => 'ok', 'map' => $map]);
        break;

    // One-time sync: fix ratings and screenshots across all lists
    case 'sync_all':
        nm_lock_acquire();
        $manifest = loadManifest($listeDir);
        // Build a map: tmdb_id -> {rating, screenshots, latest_list}
        // We pick the rating from the list where the movie was added most recently
        // (heuristic: last list in manifest order that has the movie)
        $movieData = [];
        foreach ($manifest as $entry) {
            $filePath = getListFilePath($entry['slug'], $listeDir);
            $list = loadList($filePath);
            foreach ($list as $id => $movie) {
                $id = (string)$id;
                if (!isset($movieData[$id])) {
                    $movieData[$id] = ['rating' => null, 'screenshots' => []];
                }
                // Always overwrite rating with the latest list's version (last wins), normalized
                $normalizedRating = isset($movie['your-rating']) ? nm_normalize_rating($movie['your-rating']) : null;
                if ($normalizedRating !== null) {
                    $movieData[$id]['rating'] = $normalizedRating;
                }
                if (isset($movie['screenshots'])) {
                    $movieData[$id]['screenshots'] = array_values(
                        array_unique(array_merge($movieData[$id]['screenshots'], $movie['screenshots']))
                    );
                }
            }
        }

        // Now write back the unified data
        $updatedCount = 0;
        foreach ($manifest as $entry) {
            $filePath = getListFilePath($entry['slug'], $listeDir);
            $list = loadList($filePath);
            $changed = false;
            foreach ($list as $id => &$movie) {
                $id = (string)$id;
                if (isset($movieData[$id])) {
                    if ($movieData[$id]['rating'] !== null && (!isset($movie['your-rating']) || $movie['your-rating'] !== $movieData[$id]['rating'])) {
                        $movie['your-rating'] = $movieData[$id]['rating'];
                        $changed = true;
                    }
                    $existingSs = isset($movie['screenshots']) ? $movie['screenshots'] : [];
                    if ($movieData[$id]['screenshots'] !== $existingSs) {
                        $movie['screenshots'] = $movieData[$id]['screenshots'];
                        $changed = true;
                    }
                }
            }
            unset($movie);
            if ($changed) {
                saveList($filePath, $list);
                $updatedCount++;
            }
        }
        echo json_encode(['status' => 'synced', 'lists_updated' => $updatedCount]);
        break;

    default:
        echo json_encode(['error' => 'Unknown action']);
        break;
}
?>

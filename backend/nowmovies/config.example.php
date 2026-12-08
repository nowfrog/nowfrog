<?php
/**
 * NowMovies private configuration (template).
 *
 * Do NOT upload this file into public_html. Copy it to
 *     ~/nowmovies-private/config.php          (next to public_html, NOT inside it)
 * and chmod 600 it. admin/lib.php looks for, in this order:
 *     1. the path in the NOWMOVIES_CONFIG environment variable (if set)
 *     2. dirname(public_html/nowmovies/admin, 3) . '/nowmovies-private/config.php'
 * Never commit the real file: it holds the TMDB key, the admin password hash and the
 * token signing secret.
 */

return [
    // TMDB v3 API key (https://www.themoviedb.org/settings/api).
    // When migrating, copy the value of $apiKey from the current live admin/update_list.php.
    'tmdb_api_key' => 'PUT-YOUR-TMDB-V3-API-KEY-HERE',

    // bcrypt hash of the admin password (never the password itself).
    // When migrating, copy the value of $adminPassword from the current live admin/update_list.php.
    // To make a new one:
    //     php -r 'echo password_hash("your-new-password", PASSWORD_DEFAULT), PHP_EOL;'
    'admin_password_hash' => '$2y$10$REPLACE.WITH.A.REAL.BCRYPT.HASH.....................',

    // Secret used to sign the app's Bearer tokens: at least 32 random bytes, hex-encoded.
    // Generate it with:
    //     php -r 'echo bin2hex(random_bytes(32)), PHP_EOL;'
    // Changing it logs out every device that holds a token.
    'token_secret' => 'REPLACE-WITH-64-HEX-CHARACTERS-FROM-bin2hex-random_bytes-32',

    // Lifetime of app tokens, in days.
    'token_ttl_days' => 180,

    // Optional: path to a CA bundle if the host's TLS roots are too old to verify TMDB.
    // 'ca_bundle' => '/home/USER/nowmovies-private/cacert.pem',
];

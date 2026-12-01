#!/usr/bin/env php
<?php
// Chaptarr Custom Script connection: email imported ebooks to EBOOK_EMAIL_TO.
//
// Chaptarr's built-in Email connection can attach books, but it fires on every
// import — audiobook imports would send an empty email to the same address.
// This script only sends when the import contains ebook files, one email per
// file, and stays silent for audiobooks.
//
// Runs inside the chaptarr container, which ships php-cli + php-curl (for
// m4b-tool) but no python/curl/sendmail, hence PHP + libcurl SMTP.
//
// Config (container environment, set from docker-compose/media-services/.env):
//   EBOOK_SMTP_HOST, EBOOK_SMTP_PORT (465 = implicit TLS, else STARTTLS),
//   EBOOK_SMTP_USER, EBOOK_SMTP_PASSWORD, EBOOK_EMAIL_FROM,
//   EBOOK_EMAIL_TO (comma-separated)
//   EBOOK_SMTP_SECURITY (optional: ssl | starttls | none, default from port)

const EBOOK_TYPES = [
    'epub'  => 'application/epub+zip',
    'kepub' => 'application/epub+zip',
    'pdf'   => 'application/pdf',
    'mobi'  => 'application/x-mobipocket-ebook',
    'azw'   => 'application/vnd.amazon.ebook',
    'azw3'  => 'application/vnd.amazon.ebook',
];

function env(string $name, string $default = ''): string
{
    $value = getenv($name);
    return ($value === false || trim($value) === '') ? $default : trim($value);
}

function fail(string $message): void
{
    fwrite(STDERR, "send-ebook: $message\n");
    exit(1);
}

function headerSafe(string $value): string
{
    return trim(preg_replace('/[\r\n]+/', ' ', $value));
}

function loadConfig(): array
{
    $config = [
        'host'     => env('EBOOK_SMTP_HOST'),
        'port'     => (int) env('EBOOK_SMTP_PORT', '465'),
        'user'     => env('EBOOK_SMTP_USER'),
        'password' => env('EBOOK_SMTP_PASSWORD'),
        'from'     => env('EBOOK_EMAIL_FROM'),
        'to'       => array_values(array_filter(array_map('trim', explode(',', env('EBOOK_EMAIL_TO'))))),
    ];
    $config['security'] = strtolower(env('EBOOK_SMTP_SECURITY', $config['port'] === 465 ? 'ssl' : 'starttls'));

    $missing = [];
    foreach (['host' => 'EBOOK_SMTP_HOST', 'from' => 'EBOOK_EMAIL_FROM', 'to' => 'EBOOK_EMAIL_TO'] as $key => $var) {
        if (empty($config[$key])) {
            $missing[] = $var;
        }
    }
    if ($missing) {
        fail('missing settings: ' . implode(', ', $missing));
    }
    if (!in_array($config['security'], ['ssl', 'starttls', 'none'], true)) {
        fail("EBOOK_SMTP_SECURITY must be ssl, starttls or none (got '{$config['security']}')");
    }
    if (!function_exists('curl_init')) {
        fail('php-curl is not available in this container');
    }
    return $config;
}

function buildMessage(array $config, string $subject, string $body, string $path, string $mimeType): string
{
    $boundary = 'chaptarr-' . bin2hex(random_bytes(12));
    $name = basename($path);
    // Plain filename for ASCII names; RFC 2231 (filename*) plus an RFC 2047
    // name= for clients that only read Content-Type, when it isn't ASCII.
    if (preg_match('/^[\x20-\x7E]*$/', $name) && strpbrk($name, '"\\') === false) {
        $typeName = "name=\"$name\"";
        $dispositionName = "filename=\"$name\"";
    } else {
        $typeName = 'name="' . mb_encode_mimeheader($name, 'UTF-8', 'B', '') . '"';
        $dispositionName = "filename*=UTF-8''" . rawurlencode($name);
    }
    $domain = substr(strrchr($config['from'], '@'), 1) ?: 'localhost';

    $lines = [
        'From: ' . headerSafe($config['from']),
        'To: ' . implode(', ', array_map('headerSafe', $config['to'])),
        'Subject: ' . mb_encode_mimeheader(headerSafe($subject), 'UTF-8', 'B', "\r\n"),
        'Date: ' . date(DATE_RFC2822),
        'Message-ID: <' . bin2hex(random_bytes(16)) . "@$domain>",
        'MIME-Version: 1.0',
        "Content-Type: multipart/mixed; boundary=\"$boundary\"",
        '',
        "--$boundary",
        'Content-Type: text/plain; charset=UTF-8',
        'Content-Transfer-Encoding: 8bit',
        '',
        // SMTP needs CRLF line endings; many servers reject bare LF.
        preg_replace('/\r\n|\r|\n/', "\r\n", $body),
        '',
        "--$boundary",
        "Content-Type: $mimeType; $typeName",
        'Content-Transfer-Encoding: base64',
        "Content-Disposition: attachment; $dispositionName",
        '',
        rtrim(chunk_split(base64_encode(file_get_contents($path)), 76, "\r\n")),
        "--$boundary--",
        '',
    ];
    return implode("\r\n", $lines);
}

// Returns null on success, or the curl error.
function sendMessage(array $config, string $message): ?string
{
    $scheme = $config['security'] === 'ssl' ? 'smtps' : 'smtp';
    $stream = fopen('php://temp', 'w+');
    fwrite($stream, $message);
    rewind($stream);

    $ch = curl_init();
    curl_setopt_array($ch, [
        CURLOPT_URL            => "$scheme://{$config['host']}:{$config['port']}",
        CURLOPT_USE_SSL        => $config['security'] === 'none' ? CURLUSESSL_NONE : CURLUSESSL_ALL,
        CURLOPT_MAIL_FROM      => $config['from'],
        CURLOPT_MAIL_RCPT      => $config['to'],
        CURLOPT_UPLOAD         => true,
        CURLOPT_INFILE         => $stream,
        CURLOPT_INFILESIZE     => strlen($message),
        CURLOPT_CONNECTTIMEOUT => 30,
        CURLOPT_TIMEOUT        => 300,
    ]);
    if ($config['user'] !== '') {
        curl_setopt($ch, CURLOPT_USERNAME, $config['user']);
        curl_setopt($ch, CURLOPT_PASSWORD, $config['password']);
    }

    $ok = curl_exec($ch);
    $error = curl_error($ch);
    fclose($stream);
    return $ok === false ? $error : null;
}

$event = env('Chaptarr_EventType');

if ($event === 'Test') {
    $config = loadConfig();
    echo "send-ebook: config OK — ebooks will be sent to " . implode(', ', $config['to'])
        . " via {$config['host']}:{$config['port']} ({$config['security']})\n";
    exit(0);
}

if ($event !== 'Download') {
    exit(0);
}

$ebooks = [];
foreach (array_filter(explode('|', env('Chaptarr_AddedBookPaths'))) as $path) {
    $ext = strtolower(pathinfo($path, PATHINFO_EXTENSION));
    if (isset(EBOOK_TYPES[$ext])) {
        $ebooks[$path] = EBOOK_TYPES[$ext];
    }
}

if (!$ebooks) {
    echo "send-ebook: no ebook files in this import, nothing to send\n";
    exit(0);
}

$config = loadConfig();
$title = headerSafe(env('Chaptarr_Book_Title', 'Unknown title'));
$author = headerSafe(env('Chaptarr_Author_Name', 'Unknown author'));
$failures = 0;

foreach ($ebooks as $path => $mimeType) {
    if (!is_readable($path)) {
        fwrite(STDERR, "send-ebook: cannot read $path\n");
        $failures++;
        continue;
    }
    $sizeMb = round(filesize($path) / 1048576, 1);
    $message = buildMessage(
        $config,
        "$title - $author",
        "$title by $author\n\nImported by Chaptarr: " . basename($path) . " ($sizeMb MB)\n",
        $path,
        $mimeType
    );
    $error = sendMessage($config, $message);
    if ($error !== null) {
        fwrite(STDERR, "send-ebook: failed to send " . basename($path) . ": $error\n");
        $failures++;
        continue;
    }
    echo 'send-ebook: sent ' . basename($path) . " ($sizeMb MB) to " . implode(', ', $config['to']) . "\n";
}

exit($failures > 0 ? 1 : 0);

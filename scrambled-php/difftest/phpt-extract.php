<?php
/**
 * Extract runnable cases from PHP's own .phpt tests (Zend/tests, tests/lang,
 * ext/tokenizer/tests, ...). Runs under the VANILLA php.
 *
 *   phpt-extract.php <tree-root> <list-out> <subdir>...
 *
 * <tree-root> is a writable copy of php-src (only <subdir>s are scanned). For
 * each foo.phpt the --FILE-- (or --FILEEOF--) section is written next to it as
 * foo.php -- the same name run-tests.php uses, so __FILE__-relative includes of
 * sibling .inc files work -- plus foo.php.meta.json with --INI--, --ARGS--,
 * --STDIN-- and --ENV--. Tests are skipped (and counted per reason) if:
 *   * they need a SAPI feature we cannot honor from the CLI (--CGI--, --POST--,
 *     --GET--, --COOKIE--, --PUT--, --FILE_EXTERNAL--, --REDIRECTTEST--, ...),
 *   * --EXTENSIONS-- names an extension not compiled into the image,
 *   * --SKIPIF-- prints "skip" under the vanilla interpreter.
 * The list of extracted cases (paths relative to <tree-root>) goes to <list-out>.
 */

[$self, $root, $listOut] = $argv;
$subdirs = array_slice($argv, 3);
$root = rtrim($root, '/');
$php = PHP_BINARY;
$unsupported = ['CGI', 'POST', 'POST_RAW', 'PUT', 'GET', 'COOKIE', 'GZIP_POST', 'DEFLATE_POST',
    'FILE_EXTERNAL', 'REDIRECTTEST', 'PHPDBG', 'EXPECTHEADERS'];
$loaded = array_map('strtolower', get_loaded_extensions());
$stats = [];
$cases = [];
$skip = function ($reason) use (&$stats) { $stats[$reason] = ($stats[$reason] ?? 0) + 1; };

foreach ($subdirs as $sub) {
    $it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator("$root/$sub", FilesystemIterator::SKIP_DOTS));
    $files = [];
    foreach ($it as $f) {
        if ($f->isFile() && $f->getExtension() === 'phpt') $files[] = $f->getPathname();
    }
    sort($files);
    foreach ($files as $phpt) {
        $sec = parse_phpt(file_get_contents($phpt));
        if ($sec === null) { $skip('malformed'); continue; }
        $bad = array_intersect($unsupported, array_keys($sec));
        if ($bad) { $skip('needs --' . reset($bad) . '--'); continue; }
        if (!isset($sec['FILE']) && !isset($sec['FILEEOF'])) { $skip('no --FILE--'); continue; }
        $dir = dirname($phpt);
        $base = substr($phpt, 0, -5);
        if (isset($sec['EXTENSIONS'])) {
            $need = array_filter(array_map('trim', preg_split('/\s+/', $sec['EXTENSIONS'])));
            $missing = array_diff(array_map('strtolower', $need), $loaded);
            if ($missing) { $skip('missing extension'); continue; }
        }
        $ini = [];
        foreach (preg_split('/\R/', $sec['INI'] ?? '') as $line) {
            $line = trim($line);
            if ($line === '' || $line[0] === ';' || strpos($line, '=') === false) continue;
            [$k, $v] = array_map('trim', explode('=', $line, 2));
            $ini[$k] = $v; // {PWD}/{TMP} are substituted at run time (difftest.php)
        }
        if (isset($sec['SKIPIF'])) {
            file_put_contents("$base.skip.php", $sec['SKIPIF']);
            $d = '';
            foreach ($ini as $k => $v) $d .= ' -d ' . escapeshellarg("$k=" . str_replace(['{PWD}', '{TMP}'], [$dir, sys_get_temp_dir()], $v));
            $o = shell_exec('cd ' . escapeshellarg($dir) . ' && SKIP_SLOW_TESTS=1 SKIP_ONLINE_TESTS=1 NO_INTERACTION=1 TEST_PHP_EXECUTABLE='
                . escapeshellarg($php) . ' timeout 20 ' . escapeshellarg($php) . " -n$d " . escapeshellarg("$base.skip.php") . ' 2>&1');
            @unlink("$base.skip.php");
            if (preg_match('/^\s*skip/i', (string)$o)) { $skip('SKIPIF says skip'); continue; }
        }
        $code = $sec['FILE'] ?? rtrim($sec['FILEEOF'], "\r\n");
        file_put_contents("$base.php", $code);
        $meta = [];
        if ($ini) $meta['ini'] = $ini;
        if (isset($sec['ARGS'])) $meta['args'] = preg_split('/\s+/', trim($sec['ARGS']), -1, PREG_SPLIT_NO_EMPTY);
        if (isset($sec['STDIN'])) $meta['stdin'] = $sec['STDIN'];
        if (isset($sec['ENV'])) {
            foreach (preg_split('/\R/', trim($sec['ENV'])) as $line) {
                if (strpos($line, '=') !== false) {
                    [$k, $v] = explode('=', $line, 2);
                    $meta['env'][trim($k)] = $v;
                }
            }
        }
        if ($meta) file_put_contents("$base.php.meta.json", json_encode($meta));
        $cases[] = substr("$base.php", strlen($root) + 1);
    }
}
file_put_contents($listOut, implode("\n", $cases) . "\n");
ksort($stats);
fprintf(STDERR, "extracted %d case(s)\n", count($cases));
foreach ($stats as $r => $n) fprintf(STDERR, "  skipped %5d  %s\n", $n, $r);

function parse_phpt($text) {
    $sec = [];
    $cur = null;
    foreach (preg_split('/(?<=\n)/', $text) as $line) {
        if (preg_match('/^--([_A-Z]+)--\r?\n?$/', $line, $m)) {
            $cur = $m[1];
            $sec[$cur] = '';
            continue;
        }
        if ($cur === null) return null;
        $sec[$cur] .= $line;
    }
    return $sec;
}

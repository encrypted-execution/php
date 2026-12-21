<?php
/**
 * Differential test driver for the scrambled PHP dialect. Runs under the
 * VANILLA php (php.vanilla) inside the scrambled image.
 *
 *   difftest.php run     --php BIN --root DIR --list FILE --out DIR [--jobs N] [--timeout S]
 *       Run every case in FILE (paths relative to DIR) with BIN, in parallel.
 *       Per case writes OUT/<case>.out (stdout), .err (stderr), .rc (exit code).
 *       A case may have a sidecar <case>.meta.json: {"ini":{k:v}, "args":[..],
 *       "stdin":"..", "env":{k:v}} (produced by phpt-extract.php).
 *
 *   difftest.php opdump  --php BIN --root DIR --list FILE --out DIR --wrapper W [--jobs N]
 *       Compile (never execute) every case via opcache_compile_file() under
 *       BIN with the opcode dump enabled (opcache.opt_debug_level=0x10000,
 *       before the optimizer). OUT/<case>.out holds the dump + diagnostics.
 *       W is a tiny script calling opcache_compile_file($argv[1]) -- vanilla
 *       spelling for php.vanilla, transformed spelling for the scrambled php.
 *
 *   difftest.php compare --a DIR --b DIR --list FILE [--report FILE] [--exclude FILE]
 *       Compare two result trees case by case (stdout, stderr, exit code).
 *       Prints a summary; lists mismatches in --report. Exit 1 on mismatch.
 *       --exclude: cases (one per line) to ignore, e.g. nondeterministic ones.
 */

if ($argc < 2) {
    fwrite(STDERR, "usage: difftest.php run|opdump|compare ...\n");
    exit(2);
}
$mode = $argv[1];
$opt = [];
for ($i = 2; $i < $argc; $i++) {
    if (substr($argv[$i], 0, 2) === '--') {
        $opt[substr($argv[$i], 2)] = $argv[++$i] ?? '';
    }
}
$list = array_values(array_filter(array_map('trim', file($opt['list'] ?? '/dev/null') ?: [])));

if ($mode === 'compare') {
    exit(compare($opt, $list));
}

$php = $opt['php'];
$root = rtrim($opt['root'], '/');
$out = rtrim($opt['out'], '/');
$jobs = (int)($opt['jobs'] ?? 8);
$timeout = (int)($opt['timeout'] ?? 30);

$queue = $list;
$running = [];
$done = 0;
$total = count($queue);
while ($queue || $running) {
    while ($queue && count($running) < $jobs) {
        $case = array_shift($queue);
        $running[] = start($mode, $case, $php, $root, $out, $timeout, $opt);
    }
    foreach ($running as $k => $r) {
        $st = proc_get_status($r['proc']);
        if (!$st['running']) {
            proc_close($r['proc']);
            // proc_close's rc is unreliable after proc_get_status; the shell
            // wrapper records the real exit code itself.
            unset($running[$k]);
            $done++;
            if ($done % 500 === 0) {
                fwrite(STDERR, "  $done/$total\n");
            }
        }
    }
    usleep(2000);
}
exit(0);

function start($mode, $case, $php, $root, $out, $timeout, $opt) {
    $path = "$root/$case";
    $dir = dirname($path);
    $meta = [];
    if (is_file("$path.meta.json")) {
        $meta = json_decode(file_get_contents("$path.meta.json"), true) ?: [];
    }
    @mkdir(dirname("$out/$case"), 0777, true);
    $args = [$php, '-n',
        '-d', 'error_reporting=-1', '-d', 'display_errors=1', '-d', 'log_errors=0',
        '-d', 'html_errors=0', '-d', 'display_startup_errors=1', '-d', 'memory_limit=256M'];
    if ($mode === 'opdump') {
        $args = array_merge($args, ['-d', 'zend_extension=opcache', '-d', 'opcache.enable_cli=1',
            '-d', 'opcache.opt_debug_level=0x10000', '-d', 'opcache.file_update_protection=0',
            $opt['wrapper'], $path]);
    } else {
        foreach (($meta['ini'] ?? []) as $k => $v) {
            $args[] = '-d';
            $args[] = $k . '=' . str_replace(['{PWD}', '{TMP}'], [$dir, sys_get_temp_dir()], $v);
        }
        $args[] = $path;
        foreach (($meta['args'] ?? []) as $a) {
            $args[] = $a;
        }
    }
    $cmd = 'timeout -k 2 ' . (int)$timeout . ' ' . implode(' ', array_map('escapeshellarg', $args));
    $o = escapeshellarg("$out/$case");
    $stdin = isset($meta['stdin']) ? "$path.stdin" : '/dev/null';
    if (isset($meta['stdin']) && !is_file($stdin)) {
        file_put_contents($stdin, $meta['stdin']);
    }
    // opcode dump goes to stderr; merge it into .out for opdump mode
    $redir = $mode === 'opdump' ? ">$o.out 2>&1" : ">$o.out 2>$o.err";
    $sh = "$cmd <" . escapeshellarg($stdin) . " $redir; echo \$? >$o.rc";
    $env = array_merge(getenv(), ['TEST_PHP_EXECUTABLE' => $php, 'SKIP_SLOW_TESTS' => '1',
        'SKIP_ONLINE_TESTS' => '1', 'NO_INTERACTION' => '1'], $meta['env'] ?? []);
    $proc = proc_open(['/bin/sh', '-c', $sh], [0 => ['file', '/dev/null', 'r'],
        1 => ['file', '/dev/null', 'w'], 2 => ['file', '/dev/null', 'w']], $pipes, $dir, $env);
    return ['proc' => $proc, 'case' => $case];
}

function normalize($s) {
    // Normalize only incidental noise; anything semantic must match exactly.
    $s = str_replace("\r\n", "\n", $s);
    // object handles / resource ids are deterministic per process; leave as-is
    return rtrim($s);
}

function compare($opt, $list) {
    $a = rtrim($opt['a'], '/');
    $b = rtrim($opt['b'], '/');
    $exclude = [];
    if (!empty($opt['exclude']) && is_file($opt['exclude'])) {
        $exclude = array_flip(array_filter(array_map('trim', file($opt['exclude']))));
    }
    $same = 0; $diff = []; $skipped = 0;
    foreach ($list as $case) {
        if (isset($exclude[$case])) { $skipped++; continue; }
        $mism = [];
        foreach (['rc', 'out', 'err'] as $ext) {
            $x = @file_get_contents("$a/$case.$ext");
            $y = @file_get_contents("$b/$case.$ext");
            if ($x === false && $y === false) continue;
            if (normalize((string)$x) !== normalize((string)$y)) {
                $mism[] = $ext;
            }
        }
        if ($mism) {
            $diff[$case] = $mism;
        } else {
            $same++;
        }
    }
    $n = count($list) - $skipped;
    printf("compared %d case(s): %d identical, %d mismatched, %d excluded\n", $n, $same, count($diff), $skipped);
    $rep = '';
    foreach ($diff as $case => $m) {
        $rep .= "$case\t" . implode(',', $m) . "\n";
    }
    if (!empty($opt['report'])) {
        file_put_contents($opt['report'], $rep);
    } else {
        echo $rep;
    }
    return $diff ? 1 : 0;
}

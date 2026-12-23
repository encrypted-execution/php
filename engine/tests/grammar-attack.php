<?php
/*
 * Grammar recovery from syntax-error output (engine/tests/grammar-errors-test.sh).
 * Runs INSIDE an image built with SCRAMBLE_GRAMMAR=true, as root, under
 * php.vanilla:
 *
 *   php.vanilla grammar-attack.php MODE TARGET_GRAMMAR_SEED
 *     MODE hidden:  the image's dialect builds (no expected-token list,
 *                   dialect spelling in "unexpected token")
 *     MODE control: the same builds with EE_GRAMMAR_KEEP_EXPECTED=1, i.e. PHP's
 *                   vanilla bison messages (what #22 shipped)
 *
 * The attacker is as strong as possible short of the secret grammar: it knows
 * the dialect's SPELLING (the lexical token map without its "@grammar."
 * entries), the public variant table (php-scrambler --grammar-space) and the
 * public source, and it sees the error output of probes it submits. It never
 * runs code: every probe is a syntax error.
 *
 *   fingerprint  one vanilla-order probe per construct (12 probes). The
 *                attacker builds the public PHP source with reference
 *                grammars (6 builds cover every variant, and every
 *                combination of the constructs one probe can mix: if/altif,
 *                try/catch, class/method) and matches the target's messages
 *                against theirs.
 *   prefix       adaptive: the probe in a CANDIDATE order followed by a line
 *                that is always a syntax error (`1 1`). If the parser reaches
 *                that line, everything before it parsed: the candidate is the
 *                dialect's order. Uses only the line number of the error.
 *   decode       `$x = 1 <token>;` for some keywords/operators: is the
 *                unexpected token named by its vanilla name (translating the
 *                dialect's spelling)?
 *
 * Output: lines "RESULT key value" for the shell test to check.
 */
$mode = $argv[1] ?? 'hidden';
$targetSeed = $argv[2] ?? 'att-target';
$keep = $mode === 'control' ? '1' : '0';
$W = "/tmp/att-$mode";
$MAP = '/var/lib/encrypted-execution/token-map.json';
$T = '/usr/local/bin/ee-transform.php';
@mkdir("$W/probe", 0700, true);
@mkdir("$W/dial", 0700, true);

function sh(string $cmd): string { return (string) shell_exec($cmd . ' 2>&1'); }

// ---- the public variant table
$space = [];
foreach (explode("\n", trim(sh('php-scrambler --grammar-space'))) as $i => $line) {
    if ($i === 0) { continue; }
    if (!preg_match('/^(\S+) vanilla=(\S+) variants=(\S+)$/', $line, $m)) { fwrite(STDERR, "bad space line $line\n"); exit(2); }
    $space[$m[1]] = explode(',', $m[3]);
}
$names = array_keys($space);

// ---- builds (same lexical seed: same spelling everywhere)
function build(string $name, array $env): array {
    global $W, $MAP, $keep;
    $e = 'SCRAMBLE_SEED=att-lex SCRAMBLE_GRAMMAR=on EE_GRAMMAR_KEEP_EXPECTED=' . $keep;
    foreach ($env as $k => $v) { $e .= " $k=" . escapeshellarg($v); }
    $out = sh("$e ee-build-dialect --scanner-opt O1");
    if (!is_file('/usr/local/bin/php.scrambled') || !str_contains($out, 'installed')) {
        fwrite(STDERR, "build $name failed:\n$out\n"); exit(2);
    }
    copy('/usr/local/bin/php.scrambled', "$W/php-$name"); chmod("$W/php-$name", 0700);
    $map = json_decode(file_get_contents($MAP), true);
    $g = [];
    foreach ($map as $k => $v) { if (str_starts_with($k, '@grammar.')) { $g[substr($k, 9)] = $v; unset($map[$k]); } }
    return [$map, $g];
}
// reference j: every construct's variant j (mod its count); the second
// construct of a pair one probe can mix runs on j / (first's count), so that
// j = 0..5 covers every combination of if x altif (3 x 2), try x catch and
// class x method (2 x 2)
$second = ['altif' => 3, 'catch' => 2, 'method' => 2];
function refIndex(int $j): string {
    global $space, $second;
    $idx = 0; $radix = 1;
    foreach ($space as $c => $vs) {
        $n = count($vs);
        $v = intdiv($j, $second[$c] ?? 1) % $n;
        $idx += $v * $radix; $radix *= $n;
    }
    return (string) $idx;
}
[$lex, $truth] = build('target', ['SCRAMBLE_GRAMMAR_SEED' => $targetSeed]);
$refs = [];
for ($j = 0; $j < 6; $j++) {
    [$l, $g] = build("ref$j", ['SCRAMBLE_GRAMMAR_INDEX' => refIndex($j)]);
    if ($l != $lex) { fwrite(STDERR, "reference $j has another spelling\n"); exit(2); }
    $refs[$j] = $g;
}
file_put_contents("$W/lex.json", json_encode($lex));

function run(string $bin, string $file): string {
    global $W;
    return sh("$W/php-$bin -d display_errors=1 -d log_errors=0 -d html_errors=0 " . escapeshellarg($file));
}
/** vanilla source -> dialect file (fixed path), with these grammar entries */
function dialect(string $name, string $src, array $grammar): string {
    global $W, $T, $lex;
    $map = $lex;
    foreach ($grammar as $c => $v) { $map["@grammar.$c"] = $v; }
    file_put_contents("$W/m.json", json_encode($map));
    file_put_contents("$W/probe/$name.php", $src);
    sh("php.vanilla $T $W/probe/$name.php $W/dial/$name.php $W/m.json");
    return "$W/dial/$name.php";
}

$transcript = [];   // every error message the attacker saw
$probes = [
    // group => [constructs], [probe sources]
    'if'       => [['if', 'altif'], ["<?php\nif (\$a) {\n\$b;\n}\n", "<?php\nif (\$a):\n\$b;\nendif;\n"]],
    'while'    => [['while'], ["<?php\nwhile (\$a) {\n\$b;\n}\n"]],
    'do'       => [['do'], ["<?php\ndo {\n\$b;\n} while (\$a);\n"]],
    'for'      => [['for'], ["<?php\nfor (\$i = 0; \$i < 1; \$i++) {\n\$b;\n}\n"]],
    'foreach'  => [['foreach'], ["<?php\nforeach (\$a as \$v) {\n\$b;\n}\n"]],
    'switch'   => [['switch'], ["<?php\nswitch (\$a) {\ncase 1:\n\$b;\n}\n"]],
    'match'    => [['match'], ["<?php\n\$x = match (\$a) {\n1 => 2,\n};\n"]],
    'try'      => [['try', 'catch'], ["<?php\ntry {\n\$b;\n} finally {\n\$c;\n}\n", "<?php\ntry {\n\$b;\n} catch (E \$e) {\n\$c;\n}\n"]],
    'function' => [['function'], ["<?php\nfunction f(\$a): int {\n\$b;\n}\n"]],
    'class'    => [['class', 'method'], ["<?php\nclass C extends D implements I {\n}\n", "<?php\nclass C {\nfunction m(\$a): int {\n\$b;\n}\n}\n"]],
    'closure'  => [['closure'], ["<?php\n\$f = function (\$a) use (\$b): int {\n\$c;\n};\n"]],
];

// ---- fingerprint: one vanilla-order probe per construct, matched against references
$bits = 0.0; $identified = 0; $nprobe = 0; $wrong = 0;
foreach ($probes as $gname => [$cs, $srcs]) {
    $obs = []; $ref = array_fill(0, 6, []);
    foreach ($srcs as $k => $src) {
        $f = dialect("fp-$gname-$k", $src, []);
        $obs[] = $o = run('target', $f); $nprobe++;
        $transcript[] = $o;
        for ($j = 0; $j < 6; $j++) { $ref[$j][] = run("ref$j", $f); }
    }
    $consistent = array_keys(array_filter($ref, fn($r) => $r === $obs));
    foreach ($cs as $c) {
        $cand = array_values(array_unique(array_map(fn($j) => $refs[$j][$c], $consistent)));
        $n = count($space[$c]);
        if (!in_array($truth[$c], $cand, true)) { $wrong++; continue; }
        $bits += log($n, 2) - log(count($cand), 2);
        if (count($cand) === 1) { $identified++; }
        printf("  fingerprint %-8s %d of %d variants left%s\n", $c, count($cand), $n, count($cand) === 1 ? ' (identified)' : '');
    }
}
$total = 0.0; $nc = 0;
foreach ($space as $c => $vs) { if (count($vs) > 1) { $total += log(count($vs), 2); $nc++; } }
printf("RESULT fingerprint_probes %d\n", $nprobe);
printf("RESULT fingerprint_identified %d/%d\n", $identified, $nc);
printf("RESULT fingerprint_bits %.2f/%.2f\n", $bits, $total);
printf("RESULT fingerprint_wrong %d\n", $wrong);

// ---- prefix oracle: candidate order + a line that is always a syntax error
$order = ['if' => [], 'altif' => [], 'while' => [], 'do' => [], 'for' => [], 'foreach' => [], 'switch' => [],
          'match' => [], 'try' => [], 'catch' => ['try'], 'function' => [], 'class' => [], 'method' => [], 'closure' => []];
$src1 = ['if' => 0, 'altif' => 1, 'catch' => 1, 'method' => 1];
$groupOf = ['altif' => 'if', 'catch' => 'try', 'method' => 'class'];
$found = []; $nprobe = 0; $recovered = 0;
foreach ($order as $c => $deps) {
    $src = $probes[$groupOf[$c] ?? $c][1][$src1[$c] ?? 0];
    // the sentinel goes in after the transform (vanilla PHP must parse the
    // source for the transformer to reorder it; `1 1` has no dialect lexeme)
    $sentinel = substr_count($src, "\n") + 1;
    $vs = $space[$c]; $hit = null;
    foreach ($vs as $i => $v) {
        if ($i === count($vs) - 1) { $hit = $v; break; }   // the last one by elimination
        $g = [$c => $v];
        foreach ($deps as $d) { $g[$d] = $found[$d]; }
        $f = dialect("px-$c-$i", $src, $g);
        file_put_contents($f, "1 1\n", FILE_APPEND);
        $o = run('target', $f); $nprobe++;
        $transcript[] = $o;
        if (preg_match('/unexpected integer "1"[, ].* on line (\d+)/', $o, $m) && (int) $m[1] === $sentinel) { $hit = $v; break; }
    }
    $found[$c] = $hit;
    if ($hit === $truth[$c]) { $recovered++; }
}
printf("RESULT prefix_probes %d\n", $nprobe);
printf("RESULT prefix_recovered %d/%d\n", $recovered, count($order));

// ---- decode: is a dialect token reported by its vanilla name?
$decodeTokens = ['if', 'while', 'function', 'echo', 'class', '{', '=', '=>'];
$named = 0; $asWritten = 0;
foreach ($decodeTokens as $i => $tok) {
    $o = run('target', dialect("dc-$i", "<?php\n\$x = 1 $tok;\n", []));
    $transcript[] = $o;
    $spelled = $lex[$tok] ?? $tok;
    if (str_contains($o, "unexpected token \"$tok\"") && $spelled !== $tok) { $named++; }
    if (str_contains($o, "unexpected token \"$spelled\"")) { $asWritten++; }
}
printf("RESULT decode_vanilla_names %d/%d\n", $named, count($decodeTokens));
printf("RESULT decode_dialect_spelling %d/%d\n", $asWritten, count($decodeTokens));

$all = implode("\n", $transcript);
printf("RESULT messages %d\n", preg_match_all('/Parse error/', $all));
printf("RESULT messages_with_expecting %d\n", preg_match_all('/, expecting /', $all));
file_put_contents("$W/transcript.txt", $all);

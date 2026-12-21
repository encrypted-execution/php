<?php
// Named args that SKIP an internal parameter make the engine compile that
// parameter's default-value source string (from arginfo) at runtime.
echo htmlentities("a < &lt; b", double_encode: false), "\n";
echo htmlspecialchars("'q' &amp;", double_encode: false), "\n";
echo json_encode(['a/b'], depth: 4), "\n";
echo str_pad('x', 5, pad_type: STR_PAD_LEFT), "|\n";
var_dump(array_slice([1, 2, 3], 1, preserve_keys: true));
echo number_format(1234.5, thousands_separator: ' '), "\n";
var_dump(round(2.5, mode: PHP_ROUND_HALF_EVEN));
foreach ((new ReflectionFunction('htmlspecialchars'))->getParameters() as $p) {
    if ($p->isDefaultValueAvailable()) {
        echo $p->getName(), '=', var_export($p->getDefaultValue(), true),
            $p->isDefaultValueConstant() ? ' const ' . $p->getDefaultValueConstantName() : '', "\n";
    }
}
foreach (['DateTime::format', 'mb_strimwidth', 'preg_split', 'array_filter', 'iterator_to_array', 'session_start', 'str_getcsv', 'date'] as $f) {
    $r = str_contains($f, '::') ? new ReflectionMethod($f) : new ReflectionFunction($f);
    foreach ($r->getParameters() as $p) {
        if ($p->isDefaultValueAvailable()) echo $f, ' $', $p->getName(), '=', var_export($p->getDefaultValue(), true), "\n";
    }
}

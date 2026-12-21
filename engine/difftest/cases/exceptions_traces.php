<?php
function thrower($x) { throw new RuntimeException("boom $x", 42); }
function outer() { thrower(['a' => 1]); }
try { outer(); } catch (Exception $e) {
    echo get_class($e), '|', $e->getMessage(), '|', $e->getCode(), '|', $e->getLine(), "\n";
    echo $e->getTraceAsString(), "\n";
}
function warn() { $a = []; return $a['missing']; }
var_dump(warn());
echo intdiv(1, 1), "\n";
assert(1 + 1 === 3 && (function () { return true; })());
echo "unreached?\n";

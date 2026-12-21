<?php
function inc(&...$refs) { foreach ($refs as &$r) { $r++; } }
$a = 1; $b = 2; inc($a, $b); echo "$a $b\n";

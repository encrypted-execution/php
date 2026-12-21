<?php
$r = include __DIR__ . '/include_child.inc';
echo json_encode($r['child']), $r['fn'](), "\n";
echo (require __DIR__ . '/include_child.inc')['fn'](), "\n";
var_dump(include_once __DIR__ . '/include_child.inc');

<?php
$i = 0;
start:
$i++;
if ($i < 3) goto start;
echo $i, "\n";
goto end;
echo "skipped\n";
end:
echo "end\n";
switch ($i) { case 3: echo "three\n"; break; }
$f = function () { a: static $c = 0; if (++$c < 2) goto a; return $c; };
echo $f(), "\n";

<?php
$v = '12abc';
var_dump((int)$v, ( int )$v, (integer) $v, (float)'1.5', (double)'2', (string)3, (bool)0, (boolean)1, (array)'a', (object)['a' => 1], (binary)'b');
var_dump((	int	)'7');
$s = 'str'; var_dump(isset($s[0]), empty($s[9]), $s[-1]);

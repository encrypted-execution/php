<?php
// Every string-interpolation form, in "", heredoc and backticks.
$var = 'V'; $arr = ['k' => 'K', 0 => 'Z', -1 => 'NEG', 'list' => 'L', 'class' => 'C'];
$obj = new stdClass; $obj->p = 'P'; $obj->q = new stdClass; $obj->q->r = 'R'; $obj->list = 'OL';
$null = null; $name = 'var'; $fn = fn($x) => "<$x>";
printf("%-{$var}s|\n", 'x');            // the sibling-pipeline bug: } inside a format string
printf("%-5s|%'*10s|\n", 'a', 'b');
echo "simple $var $arr[k] $arr[0] $arr[-1] $arr[list] $arr[class] $obj->p $obj->list\n";
echo "braced {$var} {$arr['k']} {$arr[0]} {$arr[-1]} {$obj->p} {$obj->q->r} {$fn('f')}\n";
echo "nullsafe {$null?->p} $null?->p {$obj?->q?->r}\n";
echo "dollar-brace ${var} ${'var'} ${name}\n";
echo "nested {$arr["k"]} {$arr["{$arr['k']}"]}x {$arr[$arr['k'] === 'K' ? 'k' : 0]}\n";
echo "literal braces { $var } {\$var} \{$var} $ {$var}}\n";
echo "chain $obj->q->r and {$obj->q->r}\n";
echo "math {$arr[1 - 1]} " . "{$arr[-1]}" . "\n";
$h = <<<EOT
heredoc $var {$arr['k']} $arr[k] $obj->p {$obj->q->r} ${var} $arr[-1]
  indented { $var } }
EOT;
echo $h, "\n";
echo <<<"QUOTED"
  quoted $var {$fn(1 + 2)}
  QUOTED;
echo "\n";
echo <<<'NOW'
nowdoc $var {$arr['k']} ?> }
NOW;
echo "\n", `echo back $var $obj->p {$arr['k']}`;
echo "esc \$var \{ \x41\u{1F600}\101\n";
echo "close-in-str } ) ; , ?> -> :: ;\n", 'single $var {$x} ?>', "\n";

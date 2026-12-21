<?php
$x = 'X';
// closing marker as substring / prefix of text, empty heredoc, marker in body
echo <<<EOT
EOTnot the end
 EOT inline
EOT . "|\n";
echo <<<EOT
EOT;
echo "[empty]\n";
$a = [<<<A
  one
  A, <<<B
    two {$x}
    B];
var_dump($a);
echo strlen(<<<E
E), "\n";
function h() { return <<<'X'
    nowdoc in fn ?> <?php }
    X; }
echo h(), "\n";
echo <<<EOT
a{$x}b{$x}
${x}
EOT;
echo "\n";

<?php
$code = file_get_contents('test-simple-static.php');
$tokens = token_get_all($code);

foreach ($tokens as $i => $token) {
    if (is_string($token)) {
        printf("%3d: CHAR    '%s'\n", $i, $token);
    } else {
        printf("%3d: %-20s '%s'\n", $i, token_name($token[0]), $token[1]);
    }
}

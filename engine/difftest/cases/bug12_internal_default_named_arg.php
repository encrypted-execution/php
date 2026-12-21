<?php
// Skipping an internal parameter whose default is a constant expression.
echo htmlspecialchars("a & &amp; b", double_encode: false), "\n";
var_dump((new ReflectionParameter('htmlspecialchars', 'flags'))->getDefaultValue());

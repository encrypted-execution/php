<?php
// Test various PHP string interpolation patterns

$name = "World";
$age = 25;
$array = ["key" => "value"];

// Test 1: Simple double-quoted string without interpolation
echo "Hello, World!\n";

// Test 2: Double-quoted string with {$var} interpolation
echo "Hello, {$name}!\n";

// Test 3: Double-quoted string with $var interpolation (no braces)
echo "Hello, $name!\n";

// Test 4: Complex interpolation with array access
echo "Value: {$array['key']}\n";

// Test 5: Single-quoted string (no interpolation)
echo 'Hello, {$name}!\n';

// Test 6: Multiple interpolations
echo "Name: {$name}, Age: {$age}\n";

// Test 7: Interpolation with operators inside braces
echo "Next year: {$age + 1}\n";

// Test 8: Nested braces (if statement)
if ($age > 18) {
    echo "Adult: {$name}\n";
}

// Test 9: Array with symbols
$data = [
    "name" => $name,
    "age" => $age
];

// Test 10: Function call with interpolated string
function greet($person) {
    return "Hello, {$person}!";
}

echo greet($name) . "\n";

// Test 11: Heredoc syntax
$text = <<<EOT
Hello, {$name}!
Your age is {$age}.
EOT;

echo $text . "\n";
?>

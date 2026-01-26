#!/usr/bin/env php
<?php
/**
 * Test case for type cast transformation
 *
 * Tests that T_*_CAST tokens are properly transformed by the token-aware transformer.
 */

// Don't run if being included as the main transformer
if (php_sapi_name() !== 'cli' || (isset($argc) && $argc >= 4)) {
    return;
}

require_once __DIR__ . '/../token-aware-transformer.php';

// Create a test dictionary
$testDict = [
    'string' => 'STR_SCRAMBLED',
    'int' => 'INT_SCRAMBLED',
    'bool' => 'BOOL_SCRAMBLED',
    'float' => 'FLOAT_SCRAMBLED',
    'array' => 'ARRAY_SCRAMBLED',
    'object' => 'OBJECT_SCRAMBLED',
    'function' => 'FUNC_SCRAMBLED',
    'echo' => 'ECHO_SCRAMBLED',
];

$dictFile = '/tmp/test-cast-dict.json';
file_put_contents($dictFile, json_encode($testDict));

// Test cases
$tests = [
    [
        'name' => 'String cast',
        'input' => '<?php $x = (string) $y; ?>',
        'expected_contains' => '(STR_SCRAMBLED)',
        'expected_not_contains' => '(string)',
    ],
    [
        'name' => 'Int cast',
        'input' => '<?php $x = (int) $y; ?>',
        'expected_contains' => '(INT_SCRAMBLED)',
        'expected_not_contains' => '(int)',
    ],
    [
        'name' => 'Bool cast',
        'input' => '<?php $x = (bool) $y; ?>',
        'expected_contains' => '(BOOL_SCRAMBLED)',
        'expected_not_contains' => '(bool)',
    ],
    [
        'name' => 'Float cast',
        'input' => '<?php $x = (float) $y; ?>',
        'expected_contains' => '(FLOAT_SCRAMBLED)',
        'expected_not_contains' => '(float)',
    ],
    [
        'name' => 'Array cast',
        'input' => '<?php $x = (array) $y; ?>',
        'expected_contains' => '(ARRAY_SCRAMBLED)',
        'expected_not_contains' => '(array)',
    ],
    [
        'name' => 'Object cast',
        'input' => '<?php $x = (object) $y; ?>',
        'expected_contains' => '(OBJECT_SCRAMBLED)',
        'expected_not_contains' => '(object)',
    ],
    [
        'name' => 'Multiple casts',
        'input' => '<?php $x = (string) $a; $y = (int) $b; ?>',
        'expected_contains' => ['(STR_SCRAMBLED)', '(INT_SCRAMBLED)'],
        'expected_not_contains' => ['(string)', '(int)'],
    ],
    [
        'name' => 'Cast in function',
        'input' => '<?php function test($x) { return (string) $x; } ?>',
        'expected_contains' => ['FUNC_SCRAMBLED', '(STR_SCRAMBLED)'],
        'expected_not_contains' => ['(string)'],
    ],
    [
        'name' => 'Cast with echo',
        'input' => '<?php echo (string) $x; ?>',
        'expected_contains' => ['ECHO_SCRAMBLED', '(STR_SCRAMBLED)'],
        'expected_not_contains' => ['(string)'],
    ],
];

// Run tests
$passed = 0;
$failed = 0;

echo "Running Type Cast Transformation Tests\n";
echo "=======================================\n\n";

foreach ($tests as $test) {
    echo "Test: {$test['name']}\n";

    try {
        $transformer = new TokenAwareTransformer($dictFile);
        $result = $transformer->transform($test['input']);

        $testPassed = true;

        // Check expected contains
        $expectedContains = is_array($test['expected_contains'])
            ? $test['expected_contains']
            : [$test['expected_contains']];

        foreach ($expectedContains as $expected) {
            if (strpos($result, $expected) === false) {
                echo "  ❌ FAILED: Expected to contain '$expected'\n";
                echo "     Got: $result\n";
                $testPassed = false;
            }
        }

        // Check expected not contains
        $expectedNotContains = is_array($test['expected_not_contains'])
            ? $test['expected_not_contains']
            : [$test['expected_not_contains']];

        foreach ($expectedNotContains as $notExpected) {
            if (strpos($result, $notExpected) !== false) {
                echo "  ❌ FAILED: Should not contain '$notExpected'\n";
                echo "     Got: $result\n";
                $testPassed = false;
            }
        }

        if ($testPassed) {
            echo "  ✅ PASSED\n";
            $passed++;
        } else {
            $failed++;
        }

    } catch (Exception $e) {
        echo "  ❌ FAILED with exception: {$e->getMessage()}\n";
        $failed++;
    }

    echo "\n";
}

// Cleanup
unlink($dictFile);

// Summary
echo "=======================================\n";
echo "Results: $passed passed, $failed failed\n";

exit($failed > 0 ? 1 : 0);

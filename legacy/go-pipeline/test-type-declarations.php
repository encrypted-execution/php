<?php
// Test file for token-aware transformer
// This file contains various type declarations that should NOT be transformed

function testFunction(int $x, string $y, ?bool $z): float {
    return 3.14;
}

function nullableReturn(?int $value): ?string {
    if ($value === null) {
        return null;
    }
    return "value: $value";
}

// PHP 8.0 union types
function unionTypes(int|float $number, string|null $text): bool|string {
    return true;
}

// PHP 8.1 intersection types
// interface A {}
// interface B {}
// function intersectionTypes(A&B $object): A&B {
//     return $object;
// }

// Mixed types
function mixedType(mixed $anything): mixed {
    return $anything;
}

// Array and callable
function arrayAndCallable(array $items, callable $callback): iterable {
    return array_map($callback, $items);
}

// Object and void
function objectAndVoid(object $obj): void {
    echo "Processing object";
}

// Keywords that SHOULD be transformed (not in type position)
$array = [1, 2, 3];
$string = "hello";
$int = 42;
$bool = true;
$float = 3.14;
$null = null;

// Static, self, parent in type context should not be transformed
class TestClass {
    public static function returnSelf(): self {
        return new self();
    }

    public static function returnStatic(): static {
        return new static();
    }
}

// Arrow functions (PHP 7.4+)
$arrow = fn(int $x): int => $x * 2;

// Property types (PHP 7.4+)
class WithProperties {
    public int $id;
    public string $name;
    private ?float $value;
    protected array $items;
}

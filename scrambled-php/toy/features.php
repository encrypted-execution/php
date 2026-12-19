<?php
// Feature-stress toy. Every construct here exercises a lexeme we intend to
// scramble (keywords, multi-char operators, single-char symbols incl. braces,
// array access, string interpolation). If scrambled output == vanilla output,
// the scramble round-trip is faithful.

declare(strict_types=1);

interface Greeter
{
    public function greet(string $who): string;
}

abstract class Base implements Greeter
{
    protected int $count = 0;

    public function bump(): void
    {
        $this->count += 1;
    }
}

final class Hello extends Base
{
    private array $log = [];

    public function greet(string $who): string
    {
        $this->bump();
        // string interpolation with {$...} and array access inside a string
        $this->log[] = "call #{$this->count} -> {$who}";
        return "Hello, {$who}!";
    }

    public function log(): array
    {
        return $this->log;
    }
}

function fib(int $n): int
{
    if ($n < 2) {
        return $n;
    }
    return fib($n - 1) + fib($n - 2);
}

$h = new Hello();
foreach (["World", "PHP", "Scrambler"] as $name) {
    echo $h->greet($name), "\n";
}

// operators: === !== && || ?? ?: -> => += ++ << >>
$a = 5;
$b = 10;
$a += 2;
$a++;
echo ($a === 7 && $b !== 0) ? "ops-ok\n" : "ops-bad\n";
$c = null;
echo ($c ?? "defaulted"), "\n";
echo (($a > 0) ?: "nonpos"), "\n";
echo (1 << 4), " ", (256 >> 2), "\n";

// array access, nested arrays, spread-ish
$map = ["one" => 1, "two" => 2, "three" => 3];
foreach ($map as $k => $v) {
    echo "{$k}={$v} ";
}
echo "\n";
echo $map["two"], "\n";

// closure + match (PHP 8)
$classify = fn(int $x): string => match (true) {
    $x < 0 => "neg",
    $x === 0 => "zero",
    default => "pos",
};
echo $classify(-3), " ", $classify(0), " ", $classify(9), "\n";

// recursion
echo "fib(10)=", fib(10), "\n";

// casts + type juggling
$n = (int) "42";
$f = (float) "3.5";
echo $n + $f, "\n";

foreach ($h->log() as $line) {
    echo $line, "\n";
}

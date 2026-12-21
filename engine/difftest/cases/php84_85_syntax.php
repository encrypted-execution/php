<?php
// @requires-php 8.5
// Syntax added in PHP 8.4 / 8.5 that has its own scanner rules or new
// grammar: pipe |>, asymmetric visibility (public(set) ...), property hooks,
// `new` without parentheses, clone-with, (void), #[\NoDiscard], closures and
// casts in constant expressions, final promoted properties, __PROPERTY__.
declare(strict_types=1);

namespace Php85;

final class Money
{
    public function __construct(
        public private(set) int $cents,
        final public readonly string $currency = 'EUR',
    ) {}

    public protected(set) array $log = [];
    PRIVATE(SET) string $note = 'n';            // upper-case modifier spelling
    public string $label {
        get => strtoupper($this->rawLabel) . ':' . __PROPERTY__;
        set(string $value) { $this->rawLabel = trim($value); }
    }
    private string $rawLabel = '';
    public int $double { get => $this->cents * 2; }

    public function add(int $c): static
    {
        $this->log[] = "add $c";
        return clone($this, ['cents' => $this->cents + $c]);
    }
    public function note(): string { return $this->note; }
}

#[\NoDiscard("use the result")]
function compute(int $x): int { return $x * 3; }

const STEP = static function (int $x): int { return $x + 1; };
const AS_INT = (int) '42';

$m = new Money(100);
$m->label = '  wallet ';
echo $m->label, PHP_EOL;
echo $m->double, PHP_EOL;
$m2 = $m->add(50);
echo $m2->cents, ' ', $m2->currency, ' ', count($m->log), ' ', $m2->note(), PHP_EOL;
class Box { public private(set) int $n = 1; }
$b = new Box();
try {
    $b->n = 2;
} catch (\Error $e) {
    echo get_class($e), ': ', $e->getMessage(), PHP_EOL;
}

echo new Money(7)->add(3)->cents, PHP_EOL;

// (first-class-callable stages, `trim(...)`, are avoided on purpose: vanilla
// PHP 8.5.14 segfaults on them in a file that also has a property set-hook)
$r = '  Hello Pipe  '
    |> 'trim'
    |> 'strtolower'
    |> (fn(string $s): string => str_replace(' ', '-', $s))
    |> 'strrev';
echo $r, PHP_EOL;
echo 5|>STEP|>'Php85\\compute', PHP_EOL;          // no whitespace around |>
(void) compute(1);
echo AS_INT + array_first([1, 2]) + array_last([3, 4]), PHP_EOL;
echo (STEP)(9), PHP_EOL;

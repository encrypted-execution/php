<?php
class Counter {
    private int $n = 0;
    public function inc(): static { $this->n++; return $this; }
    public function get(): int { return $this->n; }
    public function bind() { return function () { return $this->n; }; }
    public static function make(): static { return new static(); }
    public function __get($name) { return "magic:$name"; }
    public function __isset($name) { return $name === 'yes'; }
}
echo Counter::make()->inc()->inc()->get(), "\n";
$c = new Counter; $f = $c->bind(); echo $f(), "\n";
$g = Closure::bind(function () { return $this->n + 100; }, new Counter, Counter::class); echo $g(), "\n";
echo $c->missing, isset($c->yes) ? 'Y' : 'N', isset($c->no) ? 'Y' : 'N', "\n";
$mult = 3; $by = function ($x) use ($mult, &$c) { return $x * $mult; }; echo $by(2), "\n";
function counter() { static $n = 0, $m = [1, 2]; return ++$n; }
counter(); echo counter(), "\n";
$arr = [3, 1, 2]; usort($arr, fn($a, $b) => $a <=> $b); echo implode(',', $arr), "\n";
echo implode(',', array_map(static fn(int $x): int => $x ** 2, [1, 2, 3])), "\n";
echo (fn() => fn() => 'nested arrow')()(), "\n";

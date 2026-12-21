<?php
declare(strict_types=1);
namespace App\Sub;
use InvalidArgumentException as IAE;
use function strlen as len;
use const PHP_EOL as NL;
function f(int ...$n): int { return array_sum($n); }
function g(&...$refs) { foreach ($refs as &$r) { $r++; } }
function &refret(array &$a) { return $a[0]; }
$a = 1; $b = 2; g($a, $b); echo $a, $b, NL;
$arr = [5]; $r = &refret($arr); $r = 9; echo $arr[0], NL;
$strlen = strlen(...); $len = len(...); $m = f(...);
echo $strlen('abc'), $len('ab'), $m(1, 2, 3), NL;
$sfn = static fn($x) => $x * 2; $cl = static function () { return 'static closure'; };
echo $sfn(4), $cl(), NL;
$o = null; echo $o?->a?->b ?? 'nullsafe-null', NL;
$x = ['a' => 1, ...['b' => 2], ...[3, 4]]; echo json_encode($x), NL;
[$p, [, $q]] = [1, [2, 3]]; ['k' => $k] = ['k' => 'v']; list('k' => $k2) = ['k' => 'v2'];
echo $p, $q, $k, $k2, NL;
$v = 5; $v **= 2; $v <<= 1; $v >>= 1; $v %= 7; $v ^= 3; $v |= 8; $v &= 15; $v .= 'x'; echo $v, NL;
$n = null; $n ??= 'dflt'; echo $n, NL;
echo 1 <=> 2, 2 <=> 2, (int)(1 <> 2), (int)(1 != 1), (int)('1' == 1), (int)('1' === 1), (int)(1 !== 2), NL;
echo -1 ** 2, 2 ** -1, +-1, - -1, !!1, ~5, NL;
echo $a?-1:-2, $a?:-3, $b ? : -4, NL;
echo true ? 'a' : (false ? 'b' : 'c'), NL;
echo match(true) { default => match(1) { 1, 2 => 'm12', 3 => 'm3' } }, NL;
try { echo match(99) { 1 => 'x' }; } catch (\UnhandledMatchError $e) { echo get_class($e), NL; }
$i = 0; $i++; ++$i; $i--; --$i; echo $i, NL;
echo __NAMESPACE__, ' ', __LINE__, ' ', namespace\f(1), ' ', \App\Sub\f(2), NL;
try { throw new IAE('iae'); } catch (\LogicException | \RuntimeException $e) { echo 'caught ', $e->getMessage(), NL; } finally { echo 'finally', NL; }
$fnv = fn() => throw new \Exception('thrown-expr');
try { $fnv(); } catch (\Exception) { echo 'catch-without-var', NL; }
abstract class Base { abstract protected function t(): string; public function __toString(): string { return static::class . $this->t(); } }
final class Impl extends Base { protected function t(): string { return '!'; } }
echo new Impl, NL;
$anon = new class(3) extends Base implements \Countable { public function __construct(private int $c) {} protected function t(): string { return 'anon'; } public function count(): int { return $this->c; } };
echo count($anon), str_contains((string)$anon, 'anon') ? 'Y' : 'N', NL;
trait T { public static $ts = 'ts'; public function hello() { return 'T::hello'; } abstract public function need(): int; }
trait U { public function hello() { return 'U::hello'; } }
class UsesT { use T, U { T::hello insteadof U; U::hello as protected uhello; hello as public aliased; } public function need(): int { return 1; } public function both() { return $this->hello() . $this->uhello(); } }
echo (new UsesT)->both(), (new UsesT)->aliased(), UsesT::$ts, NL;
interface I1 { const C = 'I1C'; } interface I2 extends I1 {}
class CI implements I2 {} echo CI::C, NL;
echo (function (): iterable { yield 1; yield from [2, 3]; return 4; })()->current(), NL;
$gen = (function () { $x = yield 1; echo "got $x", NL; yield 2; })(); $gen->current(); $gen->send('s');
function nv(): never { throw new \Exception('never'); }
try { nv(); } catch (\Exception $e) { echo $e->getMessage(), NL; }
function un(int|string|null $u, \Countable&\ArrayAccess $ia = null, ?array $na = null, callable $c = null, iterable $it = [], mixed $mx = 1, object $ob = new \stdClass, false|int $fi = false, self|bool $sb = false) { return gettype($u); }
echo un(null), un('s'), un(1), NL;

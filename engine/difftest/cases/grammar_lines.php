<?php
/**
 * Grammar scrambling (SCRAMBLE_GRAMMAR) moves statement components (bodies,
 * conditions, parameter lists, ...) around; the line-directive comments the
 * transformer emits must keep every line the program can observe identical:
 * __LINE__, exception and warning lines, reflection start/end lines, doc
 * comments, and code inside heredocs / inline HTML / alternative syntax.
 */

/** Doc comment of f. */
function f(int $a, // first
           ?string $b = null): string
{
    // body comment
    return __LINE__ . ':' . $a
        . ':' . ($b ?? 'null');
}
echo f(1), "\n", f(2, 'x'), "\n";

$rf = new ReflectionFunction('f');
echo $rf->getStartLine(), '-', $rf->getEndLine(), ' ', $rf->getDocComment(), "\n";

if (__LINE__ > 0) {
    echo "if ", __LINE__, "\n";
} elseif (false) {
    echo "never\n";
} else {
    echo "never\n";
}

$i = 0;
while ($i < 2)
{
    echo "while ", __LINE__, " $i\n";
    $i++;
}
do {
    echo "do ", __LINE__, "\n";
} while (
    $i-- > 2
);

for ($j = 0;
     $j < 2;
     $j++) {
    echo "for ", __LINE__, " $j\n";
}
foreach ([10, 20] as $k
         => $v) {
    echo "foreach ", __LINE__, " $k=$v\n";
}

switch (__LINE__) {
    case 1: echo "one\n"; break;
    default:
        echo "switch ", __LINE__, "\n";
}
echo match (true) {
    false => 'no',
    default => 'match ' . __LINE__,
}, "\n";

try {
    throw new RuntimeException('thrown');
} catch (LogicException $e) {
    echo "never\n";
} catch (RuntimeException $e) {
    echo "caught ", $e->getMessage(), ' at ', $e->getLine(), ' / ', __LINE__, "\n";
} finally {
    echo "finally ", __LINE__, "\n";
}

set_error_handler(function (int $no, string $msg, string $file, int $line) {
    echo "warning '$msg' on line $line\n";
    return true;
});
$undefined = [];
echo $undefined['missing'] ?? '', $undefined['key'], "\n";
restore_error_handler();

$c = function ($x)
    use ($i): int
{
    return $x + __LINE__;
};
$rc = new ReflectionFunction($c);
echo "closure ", $c(0), ' ', $rc->getStartLine(), '-', $rc->getEndLine(), "\n";
$a = fn($x) => $x
    + __LINE__;
echo "arrow ", $a(0), "\n";

/** Doc comment of C. */
abstract class C extends ArrayObject implements Countable
{
    /** Doc comment of m. */
    public function m(
        int $x,
    ): int {
        return $x + __LINE__;
    }
    abstract protected function n(): void;
}
final class D extends C { protected function n(): void {} }
$rm = new ReflectionMethod('C', 'm');
$rk = new ReflectionClass('C');
echo "method ", (new D())->m(0), ' ', $rm->getStartLine(), '-', $rm->getEndLine(), ' ', $rm->getDocComment(), "\n";
echo "class ", $rk->getStartLine(), '-', $rk->getEndLine(), ' ', $rk->getDocComment(), "\n";

$name = 'heredoc';
if (true) {
    echo <<<EOT
    $name line {${'name'}}
      at
    EOT . ' ' . __LINE__ . "\n";
}

if (true):
    echo "alt ", __LINE__, "\n";
elseif (false):
    echo "never\n";
else:
    echo "never\n";
endif;
foreach ([1] as $v): ?>
html <?= __LINE__ ?> in foreach
<?php endforeach;
while (false): endwhile;
if (true) { ?>
html in if <?php echo __LINE__, "\n"; ?>
<?php }

function g() { return new Exception('g'); }
$e = g();
echo "trace ", $e->getLine(), ' ', $e->getTrace() === [] ? 'empty' : 'trace', "\n";
echo "end ", __LINE__, "\n";

<?php
#[Attribute(Attribute::TARGET_ALL | Attribute::IS_REPEATABLE)]
class Tag { public function __construct(public string $name = 'none', public array $opts = []) {} }
interface HasLabel { public function label(): string; }
enum Suit: string implements HasLabel {
    case Hearts = 'H'; case Spades = 'S';
    const Wild = self::Spades;
    public function label(): string { return ucfirst(strtolower($this->name)); }
    public static function fromChar(string $c): self { return self::from($c); }
}
enum Plain { case A; case B; }
#[Tag('cls'), Tag(name: 'two', opts: ['a' => [1, 2]])]
final class Box {
    public function __construct(
        #[Tag] public readonly int $w = 1,
        protected readonly ?Suit $s = null,
    ) {}
    #[Tag('m')] public function get(): static { return $this; }
}
class Enum { public $v = 'class named Enum'; }
class SubEnum extends Enum implements HasLabel { public function label(): string { return 'sub'; } }
echo Suit::Hearts->value, Suit::fromChar('S')->label(), Suit::Wild->name, count(Suit::cases()), "\n";
var_dump(Plain::A === Plain::A, Plain::A instanceof UnitEnum, Suit::tryFrom('X'));
echo (new SubEnum)->v, (new SubEnum)->label(), "\n";
$r = new ReflectionClass(Box::class);
foreach ($r->getAttributes() as $a) { echo $a->getName(), json_encode($a->getArguments()), "\n"; }
echo json_encode($r->getMethod('get')->getAttributes()[0]->getArguments()), "\n";
$b = new Box(3);
try { $b->w = 4; } catch (Error $e) { echo get_class($e), ': ', $e->getMessage(), "\n"; }
echo match(true) { $b->w > 2 => 'big', default => 'small' }, "\n";
echo $b->get()->w, "\n";

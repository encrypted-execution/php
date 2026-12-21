<?php
namespace Outer\Inner {
    const C = 'const';
    function fn1() { return __FUNCTION__; }
    class Cls { const X = 1; public static function m() { return __METHOD__ . '|' . static::class; } }
}
namespace {
    use Outer\Inner\{Cls, Cls as Alias};
    use function Outer\Inner\fn1;
    use const Outer\Inner\C;
    echo fn1(), C, Cls::m(), Alias::X, \Outer\Inner\Cls::X, "\n";
    echo namespace\strlen('abc'), "\n";
    $cls = 'Outer\Inner\Cls'; echo $cls::m(), (new $cls) instanceof Cls ? 'inst' : 'no', "\n";
    $m = 'm'; echo Cls::$m(), Cls::{'m'}(), "\n";
    $o = new stdClass; $prop = 'dyn'; $o->$prop = 1; $o->{'a b'} = 2; echo json_encode($o), $o->{'a b'}, "\n";
    $vv = 'o'; echo json_encode($$vv), json_encode(${'vv'}), "\n";
}

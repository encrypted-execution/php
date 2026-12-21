<?php
// Keywords used as identifiers: method/const/property names, named args,
// static calls, enum/readonly/match as names, keyword-named class constants.
class K {
    const IF = 'if'; const CLASS_ = 'c'; const LIST = 'list'; const NEW = 'new'; const FUNCTION = 'f';
    public $class = 'pc'; public $list = 'pl'; public $function = 'pf'; public $array = 'pa';
    public static $static = 'ss';
    static function new() { return 'K::new'; }
    function list() { return 'list()'; }
    function print($a) { return "print($a)"; }
    function array(array $array) { return count($array); }
    function for() { return 'for'; } function foreach() { return 'foreach'; }
    function echo() { return 'echo'; } function default() { return 'default'; }
    function match() { return 'match'; } function readonly() { return 'readonly'; }
    function enum() { return 'enum'; } function fn() { return 'fn'; }
    function exit() { return 'exit'; } function include() { return 'include'; }
    function __call($n, $a) { return "__call($n)"; }
    static function __callStatic($n, $a) { return "__callStatic($n)"; }
}
$k = new K;
echo K::IF, K::CLASS_, K::LIST, K::NEW, K::FUNCTION, "\n";
echo $k->class, $k->list, $k->function, $k->array, K::$static, "\n";
echo K::new(), $k->list(), $k->print(1), $k->array([1, 2]), $k->for(), $k->foreach(), "\n";
echo $k->echo(), $k->default(), $k->match(), $k->readonly(), $k->enum(), $k->fn(), $k->exit(), $k->include(), "\n";
echo $k->undefinedThing(), K::other(), "\n";
var_dump(method_exists($k, 'list'), method_exists('K', 'new'), is_callable([$k, 'foreach']));
var_dump(array_map([K::class, 'new'], [1]));
var_dump((new ReflectionClass('K'))->getConstants());
function named(int $array = 0, string $class = '', ...$list) { return "$array/$class/" . json_encode($list); }
echo named(class: 'c', array: 7), "\n";
echo named(1, 'x', 3, 4), "\n";
echo named(...['class' => 'spread']), "\n";
function enum($x) { return "enum($x)"; }
function readonly() { return 'readonly()'; }
echo enum(1), readonly(), "\n";
$enum = 'e'; $match = 'm'; $readonly = 'r'; echo $enum, $match, $readonly, "\n";
var_dump(K::class, $k::class, \K::class, namespace\K::class);

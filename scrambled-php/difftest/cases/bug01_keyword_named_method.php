<?php
// Keyword-named methods: the declaration and the call must keep the real name.
class A { function list() { return "list\n"; } static function new() { return "new\n"; } }
echo (new A)->list(), A::new();
var_dump(method_exists('A', 'list'), is_callable(['A', 'new']));

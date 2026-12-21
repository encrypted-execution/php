<?php
ini_set('zend.assertions', 1);
ini_set('assert.exception', 1);
try { assert($a = [1, 'x' => fn($y) => $y?->z ?? match($y) { 1 => 2, default => null }] && false); }
catch (AssertionError $e) { echo $e->getMessage(), "\n"; }
try { assert(new class { public function __construct() {} } instanceof stdClass); }
catch (AssertionError $e) { echo $e->getMessage(), "\n"; }

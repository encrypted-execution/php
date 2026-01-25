<?php
class Test {
    public static function foo(): static {
        return new static();
    }
}

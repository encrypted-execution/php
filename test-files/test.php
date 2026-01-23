<?php
class TestClass {
    private $value;

    public function __construct($val) {
        $this->value = $val;
    }

    public function getValue() {
        return $this->value;
    }

    public function calculate($a, $b) {
        $result = $a + $b;
        if ($result > 10) {
            return $result * 2;
        } else {
            return $result;
        }
    }

    public function testArray() {
        $arr = [1, 2, 3];
        foreach ($arr as $item) {
            echo $item . "\n";
        }
    }
}

$obj = new TestClass(42);
echo $obj->getValue();
?>

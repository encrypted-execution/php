<?php /* Template Name: Wide */ ?>
<p>line <?php echo __LINE__; ?></p>
<?php
function f() {
    return __LINE__;
}
echo f(), " ", (new ReflectionFunction('f'))->getStartLine(), "\n";
try { throw new Exception('x'); } catch (Exception $e) { echo $e->getLine(), "\n"; }

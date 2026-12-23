<?php // Plugin Name: Line Comment
/**
 * Version: 1
 */
echo __LINE__, "\n";
?>
<?php	/** Theme Name: Tabbed
 * a doc comment that starts on the tag line */ echo __LINE__, "\n";
$f = function () { return __LINE__; };
echo $f(), "\n";

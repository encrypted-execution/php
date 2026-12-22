<?php
// Several PHP blocks, inline HTML between them, an echo tag, and a file that
// ends without a close tag.
$pages = ['mixed', 'short', 'bom', 'eoftag', 'eoftag2', 'hdr', 'xml'];
?>
<h1>open-tag app</h1>
<?php foreach ($pages as $p): ?>
<a href="<?= $p ?>.php"><?= ucfirst($p) ?></a>
<?php endforeach ?>
<?php
echo htmlspecialchars("<a & b>", double_encode: false), "\n";
echo "line ", __LINE__, "\n";

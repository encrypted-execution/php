<!DOCTYPE html>
<html><head><title><?= htmlspecialchars("T&itle") ?></title></head>
<body>
<?php $items = ['a' => 1, 'b' => 2]; ?>
<ul>
<?php foreach ($items as $k => $v): ?>
  <li><?= $k ?>=<?=$v?></li>
<?php endforeach; ?>
</ul>
<?php if (true) { ?>yes<?php } ?>
<p>literal: <?php echo '<?php echo 1; ?>', "<?= x ?>", <<<EOT
heredoc <?php inside
EOT;
// comment with <?php in it
/* block <?php ?> */
echo __LINE__, "\n";
?>
after close
<?PHP echo "upper", __LINE__; ?>
<?php
echo "tail-no-close ", __LINE__, "\n";

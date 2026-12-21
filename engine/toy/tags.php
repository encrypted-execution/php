<!doctype html>
<html>
<body>
<?php
$items = ["alpha", "beta", "gamma"];
$total = 0;
foreach ($items as $idx => $item) {
    $total += strlen($item);
}
?>
<p>Count: <?php echo count($items); ?></p>
<p>Total length: <?php echo $total; ?></p>
<?php for ($i = 1; $i <= 3; $i++): ?>
<li>row <?php echo $i; ?></li>
<?php endfor; ?>
</body>
</html>

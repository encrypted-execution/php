<?php $items = ['a', 'b']; $n = 2; ?>
<ul>
<?php foreach ($items as $i => $item): ?>
  <li data-i="<?= $i ?>"><?= htmlspecialchars($item) ?></li>
<?php endforeach; ?>
</ul>
<?php if ($n > 1): ?>many<?php elseif ($n === 1): ?>one<?php else: ?>none<?php endif ?>

<?php for ($i = 0; $i < 2; $i++): echo $i; endfor; ?>

<?php while ($n-- > 0): echo 'w'; endwhile; ?>

<?php switch ($n):
    case -1: echo 'neg'; break;
    default: echo 'def';
endswitch; ?>

<?php declare(ticks=1): echo 'ticks'; enddeclare; ?>

<?php if (true) { ?>brace-html<?php } ?>

<?php if (1): ?><?php if (2): ?>nested<?php endif; ?><?php endif; ?>

<?= 'short echo', ' multi' ?>
<?=1+1?>
<?php echo 'no newline after close' ?>X
<?php echo "close tag eats one newline" ?>

<?php
// comment ending at close tag ?>after-comment
<?php # hash comment ?>after-hash
<?php /* block ?> not a close */ echo 'block-ok'; ?>
<?php echo __LINE__; // line numbers must survive the comment rewrite ?>
<?php echo __LINE__ ?>
<?php
// comment with */ inside ?>after-star
<?php echo __LINE__, "\n";

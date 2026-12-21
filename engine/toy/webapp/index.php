<?php
// A tiny web app to exercise the drop-in image end-to-end.
declare(strict_types=1);

final class Counter
{
    private array $hits = [];

    public function record(string $path): int
    {
        $this->hits[$path] = ($this->hits[$path] ?? 0) + 1;
        return $this->hits[$path];
    }
}

function render(array $rows): string
{
    $out = "";
    foreach ($rows as $k => $v) {
        $out .= "{$k} => {$v}\n";
    }
    return $out;
}

$c = new Counter();
$c->record("/");
$c->record("/");
$c->record("/about");

$data = [
    "name"   => "scrambled-php",
    "answer" => 6 * 7,
    "ok"     => (true && !false) ? "yes" : "no",
];

header("Content-Type: text/plain");
echo "== scrambled-php webapp ==\n";
echo render($data);
echo "sum(1..10) = ", array_sum(range(1, 10)), "\n";
echo "match: ", (match (3 <=> 2) { 1 => "gt", 0 => "eq", -1 => "lt" }), "\n";

<?php
// A fake of the runtime's $context, like tests/fakectx.py for the Python functions.
// Run without installing PHP:  docker run --rm -v "${PWD}:/app" -w /app php:8.3-cli php tests/test_index.php

function make_context(string $path = '/', array $query = []): object {
    $res = new class {
        public function text($body, $status = 200) { return ['body' => $body, 'statusCode' => $status]; }
        public function json($obj, $status = 200) { return ['body' => json_encode($obj), 'statusCode' => $status]; }
    };
    $ctx = new class { public $req; public $res; public $logs = []; public function log($m) { $this->logs[] = $m; } };
    $ctx->req = (object) ['path' => $path, 'query' => $query, 'method' => 'GET', 'headers' => []];
    $ctx->res = $res;
    return $ctx;
}

$handler = require __DIR__ . '/../src/index.php';
$fail = 0;
function check($name, $ok) { global $fail; echo ($ok ? 'PASS ' : 'FAIL ') . $name . PHP_EOL; if (!$ok) { $fail++; } }

$out = $handler(make_context());
check('greets the world by default', json_decode($out['body'], true) === ['message' => 'Hello, world!', 'runtime' => 'php']);
$ctx = make_context('/', ['name' => 'Ada']);
$out = $handler($ctx);
check('greets by name and logs', json_decode($out['body'], true)['message'] === 'Hello, Ada!' && count($ctx->logs) === 1);
check('ping', $handler(make_context('/ping'))['body'] === 'pong');
exit($fail ? 1 : 0);

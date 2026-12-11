<?php
// Appwrite Function (runtime php-8.3). Entrypoint: src/index.php.
// Same shape as Appwrite's PHP starter template: the file RETURNS a function, and the runtime
// calls it once per request with $context ($context->req, $context->res, $context->log()).
// No SDK and no composer packages: the hello function needs nothing, so the build has nothing to install.

return function ($context) {
    if ($context->req->path === '/ping') {
        return $context->res->text('pong');
    }
    $name = $context->req->query['name'] ?? 'world';
    $context->log('greeting ' . $name);
    return $context->res->json(['message' => "Hello, {$name}!", 'runtime' => 'php']);
};

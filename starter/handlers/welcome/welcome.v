module welcome

import laravel
import laravel.foundation
import laravel.web

pub fn show(mut r web.Request) web.Response {
	name := if app := foundation.app_from(r.ctx) { app.config.app.name } else { 'Laravel' }
	return web.html('<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${name}</title>
<style>
body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;font-family:ui-sans-serif,system-ui,sans-serif;background:#fdfdfc;color:#1b1b18}
main{max-width:36rem;padding:2rem}
h1{font-size:1.5rem;margin:0 0 .5rem}
p{color:#706f6c;line-height:1.6}
code{background:#f3f3f1;padding:.1rem .35rem;border-radius:.25rem}
</style>
</head>
<body>
<main>
<h1>Let\'s get started</h1>
<p>Laravel for V ${laravel.version} is running. Edit <code>routes/web.v</code> to add your first route, and run <code>v run . route:list</code> to see them all.</p>
</main>
</body>
</html>')
}

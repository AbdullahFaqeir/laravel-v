# Third-Party Notices

Laravel V is released under the MIT license in [LICENSE.md](LICENSE.md).
It is a port of other projects to V, and the parts taken from them keep
their own licenses, whose notices follow.

## Laravel

Laravel V follows the design, the API and the documentation of the
Laravel framework (https://github.com/laravel/framework).

```text
The MIT License (MIT)

Copyright (c) Taylor Otwell

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```

## Laravel's Go and Rust ports

Most modules are ported from Laravel's Go port, and a few pieces, such
as the service container, from its Rust port.

```text
The MIT License (MIT)

Copyright (c) Laravel Holdings Inc.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```

## Go

Code ported from Go's standard library and from golang.org/x/net,
golang.org/x/text and golang.org/x/term: mainly `laravel/flate`,
`laravel/idna`, `laravel/jsontext`, `laravel/mime`, `laravel/netip`,
`laravel/pcg`, `laravel/regexp` and `laravel/unicode`, and parts of
other modules (among them `cookie`, `crypt`, `httpclient`, `httptest`,
`mail`, `terminal`, `validation` and `web`). The test vectors in their
`testdata` folders were made with Go, by the programs in `tools/`.

```text
Copyright 2009 The Go Authors.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are
met:

   * Redistributions of source code must retain the above copyright
notice, this list of conditions and the following disclaimer.
   * Redistributions in binary form must reproduce the above
copyright notice, this list of conditions and the following disclaimer
in the documentation and/or other materials provided with the
distribution.
   * Neither the name of Google LLC nor the names of its
contributors may be used to endorse or promote products derived from
this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
"AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

## MiniJinja

`laravel/jinja` is a port of MiniJinja
(https://github.com/mitsuhiko/minijinja), by Armin Ronacher, and its
`testdata` holds MiniJinja's test templates and snapshots. Both are
under the Apache License, Version 2.0, a copy of which is in
[laravel/jinja/LICENSE](laravel/jinja/LICENSE). The V code is a
translation of MiniJinja's Rust, changed to fit V and the framework.

## rs/cors

`laravel/middleware/cors.v` ports rs/cors
(https://github.com/rs/cors), which Laravel's Go port uses.

```text
Copyright (c) 2014 Olivier Poitrey <rs@dailymotion.com>

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is furnished
to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```

## Others

These keep their license files beside the code:

- `laravel/fasthttp`: [LICENSE](laravel/fasthttp/LICENSE), from V's vanilla server (MIT).
- `laravel/mimetype`: [LICENSE](laravel/mimetype/LICENSE), from gabriel-vasile/mimetype (MIT).
- `laravel/console`: [TAILWIND-LICENSE.txt](laravel/console/TAILWIND-LICENSE.txt), the Tailwind CSS colour palette (MIT).
- `tools/jinja`: [LICENSE-MIT-unicase](tools/jinja/LICENSE-MIT-unicase), [LICENSE-MIT-unicode-ident](tools/jinja/LICENSE-MIT-unicode-ident) and [LICENSE-UNICODE-unicode-ident](tools/jinja/LICENSE-UNICODE-unicode-ident), for the Unicode tables.

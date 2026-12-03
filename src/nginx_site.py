#!/usr/bin/env python3
"""Attach one include to an existing TLS server without rewriting other blocks."""
import re
import sys
from pathlib import Path

INCLUDE = "include /etc/nginx/snippets/remote-browser.conf;"
TOKEN = re.compile(r'#[^\n]*|"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|[^\s{};#]+|[{};]')


def edit(text, domain, remove=False):
    tokens = [m for m in TOKEN.finditer(text) if not m[0].startswith('#')]
    matches = []
    for i, token in enumerate(tokens[:-1]):
        if token[0] != 'server' or tokens[i + 1][0] != '{':
            continue
        depth, directives, current = 1, [], []
        for end in range(i + 2, len(tokens)):
            value = tokens[end][0]
            if value == '{':
                depth += 1
                current = []
            elif value == '}':
                depth -= 1
                if not depth:
                    break
            elif depth == 1:
                if value == ';':
                    directives.append(current)
                    current = []
                else:
                    current.append(value.strip('"\''))
        else:
            raise ValueError('Nginx server block is not closed')
        if any(d and d[0] == 'server_name' and domain in d[1:] for d in directives):
            if any(d and d[0] == 'listen' and 'ssl' in d for d in directives):
                matches.append((i, end, directives))
    if len(matches) != 1:
        raise ValueError('需要唯一的 server_name 精确匹配且 listen 带 ssl 的 server 块')
    start, end, directives = matches[0]
    body_start, body_end = tokens[start + 1].end(), tokens[end].start()
    body = text[body_start:body_end]
    present = any(d == ['include', '/etc/nginx/snippets/remote-browser.conf'] for d in directives)
    if remove:
        if present:
            body = re.sub(r'^[ \t]*include\s+/etc/nginx/snippets/remote-browser\.conf;[ \t]*\n?', '', body, flags=re.M)
        return text[:body_start] + body + text[body_end:]
    if present:
        return text
    # Do not silently override an administrator's existing browser location.
    if re.search(r'\blocation\s+(?:\^~\s+|=\s+)?["\']?/browser(?:/|["\'\s{])', body):
        raise ValueError('目标站点已有 /browser 路径，请先处理冲突')
    return text[:body_start] + '\n    ' + INCLUDE + body + text[body_end:]


if __name__ == '__main__':
    try:
        path = Path(sys.argv[1]).resolve(strict=True)
        updated = edit(path.read_text(), sys.argv[2], len(sys.argv) > 3 and sys.argv[3] == 'remove')
        path.write_text(updated)
    except (ValueError, OSError) as exc:
        print(str(exc), file=sys.stderr)
        sys.exit(1)

#!/bin/bash
# Local copies of a long Wikipedia article and a heavy GitHub page, assets
# still from their sites, with rec.js added; and long.html, a plain long page.
cd "$(dirname "$0")"
grab() { # NAME URL BASE
  curl -sL -A 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15' "$2" |
    python3 -c "import sys,re; h=sys.stdin.read(); h=re.sub(r'(<head[^>]*>)', r'\1<base href=\"$3\">', h, count=1); h=h.replace('</body>', '<script src=\"http://127.0.0.1:8796/rec.js\"></script></body>'); h=re.sub(r'<meta[^>]+Content-Security-Policy[^>]*>', '', h, flags=re.I); print(h)" > "$1.html"
}
grab wiki https://en.wikipedia.org/wiki/United_States https://en.wikipedia.org/
grab github https://github.com/torvalds/linux/blob/master/MAINTAINERS https://github.com/
python3 - <<'P'
p = ''.join(f'<h2>Section {i}</h2><p>' + 'Lorem ipsum dolor sit amet, consectetur adipiscing elit. ' * 40 + '</p>' for i in range(300))
open('long.html', 'w').write(f'<!doctype html><meta charset=utf-8><body style="font:16px -apple-system;max-width:760px;margin:auto">{p}<script src="/rec.js"></script>')
P
ls -la *.html

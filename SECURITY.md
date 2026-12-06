# Security

Please report security problems in Copper privately, not in a public issue:

- **GitHub:** [report a vulnerability](https://github.com/copper-browser/Copper/security/advisories/new) (Security tab › Report a vulnerability). Only the maintainers see it.
- **Email:** security@exowatt.com

Say which version you ran (Settings › About), your macOS version and the steps that show the problem. A proof of concept helps.

**What counts:** anything that lets a web page, an extension or another program do through Copper what it shouldn't — read or fill saved passwords, passkeys or codes, reach the MCP server without its token, escape a site's sandbox, or make the updater install something that isn't a signed Copper release. The same goes for [copper-cloud](https://github.com/copper-browser/copper-cloud) and the Windows and Linux previews. WebKit's own bugs go to [WebKit's security process](https://webkit.org/security-policy/); tell us too if Copper makes one worse.

**What we do:** reply within three working days, confirm the problem and say when to expect a fix, ship the fix in a release (Copper updates itself), then publish a GitHub security advisory and credit you if you want to be named. We won't take action against anyone who reports in good faith, keeps the problem private until it is fixed and doesn't touch other people's data.

Only the latest release gets security fixes. The same policy is on the website: https://copper.exowatt.com/security/

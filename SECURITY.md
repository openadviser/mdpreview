# Security policy

MD Preview renders untrusted Markdown and local assets inside a Quick Look
extension, so security reports are taken seriously.

## Supported versions

Until the first public release, security fixes are made on `main`. After a
release is published, the latest release and `main` are supported; older releases
receive fixes only when explicitly announced.

| Version | Supported |
|---|---|
| `main` / latest release | Yes |
| Older releases | No |

## Reporting a vulnerability

Please report vulnerabilities privately through
[GitHub Security Advisories](https://github.com/openadviser/mdpreview/security/advisories/new).
Do not open a public issue, discussion, or pull request for an undisclosed
vulnerability.

Include, when available:

- affected version or commit;
- macOS version and architecture;
- a minimal Markdown document or asset layout that reproduces the problem;
- impact and realistic attack scenario;
- logs or screenshots with personal paths and document content removed;
- any suggested mitigation.

You should receive an acknowledgement within 3 business days and an initial
assessment within 7 business days. Coordinated disclosure timing will be agreed
with the reporter after impact and remediation are understood.

## Security boundaries

High-value report areas include:

- script execution, CSP bypass, or unexpected network access from previews;
- navigation or custom-URL-handler bypasses;
- sibling-file reads outside the active document scope;
- App Group handoff or settings tampering across trust boundaries;
- unsafe HTML, SVG, Mermaid, frontmatter, or export processing;
- denial of service that bypasses documented input and resource limits;
- release signing, notarization, update, or packaging vulnerabilities.

The project does not consider expected Markdown rendering differences, links that
open only after explicit user activation, or documented large-file degradation to
be vulnerabilities by themselves.

## Disclosure and credit

Please allow time for a fix and coordinated release before public disclosure.
Reporter credit is offered unless anonymity is requested.

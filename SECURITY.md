# Security policy

## Supported versions

Security fixes ship in releases of the latest minor version. Until 1.0.0 is
released, fixes for vulnerabilities that affect the 0.18 series also ship as
0.18.x patch releases, so you can move to 0.19, which has breaking changes, when
it suits you. Hardening that needs a breaking change ships only in 0.19 and
later; `CHANGES.rdoc` marks it `SEC`. Other versions don't get fixes, so upgrade
to a supported release to get them.

## Reporting a vulnerability

Please don't report a vulnerability in a public issue, pull request or chat
channel. Report it privately through GitHub's
[private vulnerability reporting](https://github.com/padrino/padrino-framework/security/advisories/new)
for this repository. Include the affected gem and version, what an attacker can
do, and the steps or code to reproduce it.

A maintainer will acknowledge the report, confirm whether it's a vulnerability,
and work with you on a fix and an advisory. We credit reporters in the advisory
and in `CHANGES.rdoc` unless you'd rather not be named.

This policy covers every gem in this repository, including the code that
`padrino-gen` and `padrino-admin` generate.

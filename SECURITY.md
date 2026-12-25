# Security policy

## Supported versions

Security fixes ship in releases of the latest minor version. The 0.19 series also
gets security fixes, as 0.19.x patch releases, for six months after the release
of 1.0.0, so you can take the breaking upgrade when it suits you. A fix that
needs a breaking change ships only in 1.0 and later. Other versions don't get
fixes, so upgrade to a supported release to get them.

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

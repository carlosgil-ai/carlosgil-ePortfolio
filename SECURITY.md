# Security Policy

This repository publishes portfolio documents. It runs no service and ships no
software.

## Reporting a problem

If you find a security or privacy problem, such as exposed personal data or a
credential in a published file, report it privately through
[GitHub private vulnerability reporting](https://github.com/carlosgil-ai/carlosgil-ePortfolio/security/advisories/new).
Do not open a public issue, and do not paste the sensitive material itself into
the report; describe where it is.

## Suspected credential exposure (maintainer steps)

1. Revoke or rotate the credential immediately, even if it appeared only on a
   feature branch or a deleted commit.
2. Audit the provider's access logs and limit the affected permissions.
3. Remove the credential from current files. Check history, Pages output, and
   caches without displaying the value or anything derived from it.
4. Do not rewrite published history or force-push as an automatic repair.
5. Record the root cause and add a synthetic regression test if a control
   missed it.

Secret scanning reduces risk but cannot prove that a repository is free of
credentials or personal data.

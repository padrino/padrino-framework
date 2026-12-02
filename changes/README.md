# Changelog entries for the next release

Each pull request adds its changelog entry here, in a file named after the PR number
(`changes/2600.rdoc`), one line per entry:

```
- FIX #2600 What changed, for users (@your-github-handle)
```

The prefixes are `NEW`, `FIX`, `SEC`, `REMOVE` and `WARN` (for changes that can break existing apps).
The release pull request runs `rake changes`, which moves every entry to the top of the
`== Unreleased` section of `CHANGES.rdoc` (highest PR number first) and deletes the files.

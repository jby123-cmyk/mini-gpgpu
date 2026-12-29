# Domain Docs

How the engineering skills use this repo's domain documentation.

## Before exploring, read these

- **`GLOSSARY.md`** at the repo root
- **`docs/adr/`**: the ADRs that touch the area you are about to work in

If any of these files are missing, proceed silently. `/domain-modeling` creates them when terms or decisions are resolved.

## File structure

    /
    ├── GLOSSARY.md
    ├── docs/adr/
    ├── rtl/
    └── tb/

## Use the glossary's vocabulary

When your output names a domain concept (an issue title, a refactor proposal, a hypothesis, a test name), use the term as defined in `GLOSSARY.md`.

If the concept is missing from the glossary, reconsider the term or note the gap for `/domain-modeling`.

## Flag ADR conflicts

If your output contradicts an existing ADR, say so explicitly:

> _Contradicts ADR-0007 (title), but worth reopening because…_

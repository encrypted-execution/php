# Paper: A Private Dialect of PHP

Full-surface lexical and grammar scrambling against code injection.

- `main.tex` — version 2.0 (published 28 December 2026) of the preprint
  source (Archishmat Gore, Unaffiliated, CC BY 4.0).
- `zenodo-packet.md` — version 2.0 metadata candidate and publication
  checklist.

**Version 2.0 was published on Zenodo on 28 December 2026, DOI
[10.5281/zenodo.25729321](https://doi.org/10.5281/zenodo.25729321)**
(concept DOI 10.5281/zenodo.25582267). Version 1.0 was published on
23 December 2026, DOI
[10.5281/zenodo.25582268](https://doi.org/10.5281/zenodo.25582268).
Editing this directory does not change the downloadable version 1.0 or
2.0 artifacts. Build locally with
`pdflatex main.tex` (twice for references); the generated PDF is not tracked.

The original recorded evaluation (at the source heads identified in `main.tex`)
reported: unmodified WordPress 7.2 (1,684 archived PHP files) transformed with
zero failures; 40/40 code-bearing canonical payload patterns failed to parse;
and 213/213 code-bearing, stock-parseable web shells in the inspected public
corpus failed a parse-only lint. The 1,685 transformed files (1,298 with line
directives) in `engine/docs/grammar-scrambling.md` belong to the separate
grammar-introduction run, a different repository-reported measurement set with
different transform times; the two totals are different denominators and must
not be conflated. No 1,686-file WordPress count appears in this repository's
paper or docs. The live source separately describes current merged-main
hardening and validation contracts. Those current descriptions were not used
to rewrite the original measurements or invent a new result run.

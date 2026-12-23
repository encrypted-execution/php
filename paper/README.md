# Paper: A Private Dialect of PHP

Full-surface lexical and grammar scrambling against code injection.

- `main.tex` — preprint source (9 pages when built; Archishmat Gore, Unaffiliated, CC BY 4.0).
- `zenodo-packet.md` — Zenodo metadata for the preprint upload.

The compiled PDF is distributed via Zenodo (DOI to be added after publication); build locally with `pdflatex main.tex` (twice for references).

Headline results (grammar scrambling enabled): unmodified WordPress 7.2 (1,684 PHP files) transforms with zero failures; 40/40 code-bearing canonical payload patterns fail to parse under the dialect; 213/213 code-bearing, stock-parseable web shells in a public corpus fail to parse (parse-only lint).

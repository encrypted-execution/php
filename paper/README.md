# Paper: A Private Dialect of PHP

Full-surface lexical and grammar scrambling against code injection.

- `main.tex` — live-web preprint source (Archishmat Gore, Unaffiliated, CC BY 4.0).
- `zenodo-packet.md` — metadata candidate and artifact/publication checklist.

**No PHP-paper DOI or Zenodo upload is asserted.** Build locally with
`pdflatex main.tex` (twice for references); the generated PDF is not tracked.
An intentionally uploaded, frozen PDF/source bundle would be the downloadable
original publication artifact; later edits here are live-web updates, not a new
upload or a new DOI.

The original recorded evaluation (at the source heads identified in `main.tex`)
reported: unmodified WordPress 7.2 (1,684 archived PHP files) transformed with
zero failures; 40/40 code-bearing canonical payload patterns failed to parse;
and 213/213 code-bearing, stock-parseable web shells in the inspected public
corpus failed a parse-only lint. The live source separately describes current
merged-main hardening and validation contracts. Those current descriptions were
not used to rewrite the original measurements or invent a new result run.

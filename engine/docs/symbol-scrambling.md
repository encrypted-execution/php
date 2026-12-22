# Symbol scrambling: a correction

The earlier `php/SYMBOL_SCRAMBLING_ANALYSIS.md` concluded that symbol scrambling
is *"fundamentally incompatible with PHP's architecture"* and recommended
keyword-only scrambling. That conclusion is wrong. It is an artifact of **one
specific implementation choice**, not a property of the language.

This build scrambles curly braces, parentheses, and a dozen other single-char
symbols — plus every multi-character operator — and produces byte-identical
output on programs that use array access, string interpolation, closures,
`match`, casts, and nested data. The proof is `scripts/validate.sh`.

## What the old attempt did, and why it failed

The old approach tried to scramble symbols by **permuting the `TOKENS`
character class**:

```
TOKENS [;:,.|^&+-/*=%!~$<>?@]
```

This macro feeds a single *catch-all* rule:

```
<ST_IN_SCRIPTING>{TOKENS} { RETURN_TOKEN(yytext[0]); }
```

Permuting the characters in that class cannot express a symbol remapping. The
class only controls *which single bytes are returned as their own token*. It has
three fatal interactions, all of which the old analysis correctly observed but
misattributed to "PHP's architecture":

1. **Multi-char operators.** `===`, `&&`, `->`, `<=>` etc. are matched by their
   *own* rules, earlier in the file, by maximal munch. Permuting single bytes in
   the catch-all does nothing to them — and if you try to compensate by also
   rewriting the bytes, you corrupt the operators (`===` → `;;;`).
2. **Brackets/braces are not in `TOKENS`.** `(` `)` `[` `]` `{` `}` have
   dedicated rules with nesting side-effects. The catch-all never sees them.
3. **Sub-lexer states.** String interpolation (`"{$x}"`, `"${x}"`) and variable
   offsets (`"$a[0]"`) are scanned in *different lexer states*
   (`ST_DOUBLE_QUOTES`, `ST_VAR_OFFSET`, …) with their own literal braces and
   brackets. The shared `TOKENS` macro bleeds into `ST_VAR_OFFSET`, so editing
   it perturbs string parsing far from where you intended.

The old write-up's own failure log ("array access broke", "multi-char operators
broke", "string interpolation broke") is exactly the signature of fighting these
three facts with the wrong tool.

## What actually works: per-rule lexeme replacement

Keyword scrambling never touched the character class. It renamed the **lexeme**
on a rule that returns a fixed token:

```
<ST_IN_SCRIPTING>"if" { RETURN_TOKEN(T_IF); }
      ->
<ST_IN_SCRIPTING>"g8eywozah92" { RETURN_TOKEN(T_IF); }
```

That is the whole trick, and it generalises to *every* lexeme that has (or can
be given) its own rule:

- **Multi-char operators** already have such rules. Renaming `"->"` to a unique
  symbol lexeme is identical in kind to renaming `"if"`. (The old analysis
  called operator scrambling *"extremely complex ... modifying every grammar
  rule"*; it is not — the grammar's token IDs never change, only the terminal
  spellings the scanner matches.)
- **Single-char symbols** (`; , @ ~ ! % | ^ = + - *`) get a dedicated rule
  inserted above the catch-all, and are removed from the `TOKENS` class so the
  original byte no longer lexes:
  ```
  <ST_IN_SCRIPTING>"@:;" { RETURN_TOKEN(';'); }
  TOKENS [$&./:<>?]          # ';' removed
  ```
- **Braces and parens** are renamed on their dedicated rules; their actions use
  literal `'{'`, `enter_nesting('(')`, etc., so renaming the *pattern* is
  sufficient. Crucially, the interpolation/offset rules in the other lexer
  states are **left untouched**, so `"{$x}"` and `"$a[0]"` keep working.

### Three constraints that make it correct

1. **Self-delimiting lexemes.** Scrambled operator/symbol lexemes are built from
   a non-identifier alphabet (`@~!^%|+-=:;,`), so `$obj->x` → `$obj:-x` still
   tokenises without inserting whitespace. An alphanumeric replacement would
   merge into the adjacent variable.
2. **Prefix-freedom.** No scrambled symbol lexeme may be a prefix of another, or
   maximal munch would swallow a boundary in whitespace-free source like
   `$a+-$b`. The generator enforces this across operators *and* symbols.
3. **Transformer/scanner agreement on sub-lexer states.** The source transformer
   (which uses PHP's own tokenizer) leaves interpolation openers literal
   (`T_CURLY_OPEN`, `T_DOLLAR_OPEN_CURLY_BRACES` are ignored) while scrambling
   the matching single-char close `}` — which the renamed `}` rule accepts. The
   `->` inside `"{$this->count}"` *is* a real token and *is* scrambled; the
   literal `->` in surrounding string text is not. Both render identically.

## The one genuine special case: the open tag

`<?php` is **not** scrambled by a grammar edit alone. It is recognised not
only by a rule but by a hard-coded C check in the `INITIAL`-state inline-HTML
fast path:

```c
|| (!strncasecmp((char*)YYCURSOR + 1, "php", 3) && /* <?php[ \t\r\n] */
```

That code decides where to stop emitting inline HTML. Renaming the grammar rule
leaves the C check hunting for literal `<?php`, so a renamed marker is swallowed
as HTML. Scrambling the open tag therefore needs a patch of that action too;
the opt-in `--open-tag` (`SCRAMBLE_OPEN_TAG`) does both: it adds the dialect's
secret tags to the fast-path test and to the rules, and keeps the vanilla
spellings under their vanilla conditions with a trap (ParseError) or inert
(inline HTML) action that is logged. It stays opt-in because it adds little
against a blind attacker when every other factor is on (the code after a
vanilla open tag does not parse anyway; what it adds is a precise log line,
and a gate that does not depend on the payload's tokens), and because the tag
sits in the first bytes of every served file. The **close tag `?>` is pure
`ST_IN_SCRIPTING` grammar and renames cleanly**, and is scrambled by the
`syntax` factor.

## Threat-model honesty

This is a **diversity defense**, not a confidentiality boundary. A defender who
can read the running container can recover `token-map.json`. The property it
buys is that code written in vanilla PHP — the attacker's injected payload —
will not parse under a per-build dialect it does not know. That is the Encrypted
Execution thesis applied at the language layer: diversify a contract the
attacker depends on (here, the lexical grammar) at a layer where you can afford
to.

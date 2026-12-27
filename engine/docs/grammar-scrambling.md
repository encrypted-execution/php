# Grammar scrambling: diversifying the parser, not only the lexer

*Reference implementation of the syntactic layer of polymorphic code
translation (US 10,733,303). Opt-in: `SCRAMBLE_GRAMMAR=true`,
`--build-arg SCRAMBLE_GRAMMAR=true`, `php-scrambler --grammar`.*

## 1. Summary

Lexical scrambling gives every container its own *spelling* of PHP: `if`
becomes `cqpjbpxw8`, `{` becomes `~~`, and so on. The statement *structure*
stays PHP's. Grammar scrambling also gives every dialect its own **statement
structure**. The bison grammar (`Zend/zend_language_parser.y`) is rewritten
so that the components of fifteen statement and declaration forms appear in a
different, seed-chosen order. The semantic actions stay the same, so the AST,
and therefore the compiled opcodes, are those of vanilla PHP. In one such
dialect, written in vanilla spelling for readability:

```php
// vanilla                              // one grammar-scrambled dialect
if ($x > 1) { f(); }                    if { f(); } [$x > 1]
while ($i < 3) { $i++; }                ($i < 3) while { $i++; }
return $a + 1;                          $a + 1 return;
function g(int $a): int { ... }         function g: int [int $a] { ... }
try { ... } catch (E $e) { ... }        try { ... } finally { ... } catch { ... } (E $e)
    finally { ... }
class C extends B implements I { }      class C { } implements I extends B
```

The transformer rewrites the application into the dialect at container start,
spelling and structure together. Code in vanilla statement order is a syntax
error even when every token is spelled in the dialect. The parser does not
silently read it as something else (§4.3).

| | |
|---|---|
| constructs | `if`/`elseif`, alternative-syntax `if`/`elseif`, `while`, `do`-`while`, `for`, `foreach`, `switch`, `match`, `try`, `catch`, `function`, method, closure, `class`/`interface`/`enum`, `return` |
| grammars | 49,152 (15.58 bits), every one LALR(1) with no new conflicts (§4.2, checked exhaustively) |
| AST | identical: only `$N` references are renumbered (§4.1); PHP's own language tests give identical opcode dumps, including op_array line ranges (§7) |
| line numbers | identical: `__LINE__`, warnings, exception lines and traces, reflection start/end lines, doc comments (§5.2) |
| per-container cost | +0.3 s on the dialect build with 4 CPUs (4.3 s to 4.6 s); +2.5 s on one CPU (§6) |
| transform cost | WordPress core (1,685 files): 1.2 s to 2.7 s (§6) |

## 2. What a lex/yacc interpreter lets you diversify

A language implementation built with a scanner generator and a parser
generator has well-separated layers. Each one is a *contract* between the
code and the machine that runs it, and each can be made private per instance.
Each also has a counterpart one level down, in the processor and the operating
system, where the same idea has been applied before.

| Layer (PHP / Zend) | What is diversified | Counterpart below the language | This repository |
|---|---|---|---|
| Entry point: `<?php`, `<?=` (re2c INITIAL state) | which byte sequence switches the machine into "code" mode | executable format and magic: ELF OSABI gate, loader checks | `SCRAMBLE_OPEN_TAG` |
| Lexical: keywords, operators, punctuation (re2c rules) | the spelling of every token | instruction encodings: instruction-set randomization (Kc et al. 2003; Barrantes et al. 2003) | default (`SCRAMBLE_FACTORS`) |
| **Syntactic: productions (bison rules)** | **the order and bracketing of a statement's components** | **instruction formats and operand order; the ABI calling convention (which argument goes in which register, in which order)** | **`SCRAMBLE_GRAMMAR` (this document)** |
| Semantic: AST and opcodes | the meaning of a well-formed construct (not done: the AST is kept identical on purpose, so every test and extension still applies) | opcode semantics, microcode | — |
| Library and system interface: function names, constants | the names that bind code to services | syscall numbers, symbol names, struct layout (`randstruct`) | — (see encrypted-linux for syscalls) |
| Instance | a new dialect for each container | per-boot/per-process diversity (ASLR, per-build syscall tables) | default (`SCRAMBLE_DIALECT=per-container`) |

The lexical layer corresponds to **opcode encoding**. An injected payload is
written in the public encoding and does not decode. The syntactic layer
corresponds to **operand order and the calling convention**. Even a payload
whose author knows every opcode, in this case every lexeme, still has to put
the operands in the order this machine expects. In encrypted-linux the
argument registers of a syscall are permuted per build. Here the "arguments"
of a statement (condition, body, parameter list, return type, catch list) are
permuted per dialect. In both cases the callee (the kernel entry or the bison
action) is rewritten to read its inputs from the new positions, so the
computation itself is unchanged.

The two layers are independent secrets. A dialect is a pair (lexical map,
grammar). `SCRAMBLE_SEED` draws both. `SCRAMBLE_GRAMMAR_SEED` draws the
grammar alone, so two containers can share a spelling and still reject each
other's code (§7, cross-container test).

## 3. Mechanism: grammar side

### 3.1 The rewrite

`engine/scrambler/src/grammar.rs` holds a table of constructs. Each construct
names one or more bison rule alternatives and splits the right-hand side into
lettered segments, for example `if`: `K` = `T_IF`, `C` = `'(' expr ')'`,
`B` = `statement`. Vanilla order is `KCB`. A variant is a permutation of the
letters. A trailing `[` means "the parenthesized component (`C`, `H` or `P`)
is bracketed with `[ ]` instead of `( )`". Square brackets are the dialect's
renamed `[`, so they cost no new token. For each chosen variant the scrambler:

1. finds the rule alternative textually, exactly once, in the rules section.
   Each segment must be present, in order, and the alternative must be followed
   by its action and then `|` or `;`. A PHP version whose grammar moved stops
   the build: the rewrite is strict, like the lexical patches;
2. emits the segments in the new order;
3. renumbers every `$N` / `$<type>N` in the action to the symbol's new
   position. Mid-rule actions (`T_CLASS { $<num>$ = CG(zend_lineno); }`) may
   only move with symbols that precede them. A table entry that would let a
   mid-rule action see a symbol not yet parsed is rejected;
4. if the body of a declaration (function, method, closure, class) is no longer
   last, inserts `ee_end_lineno`, an empty rule that records `CG(zend_lineno)`,
   right after the body, and sets the declaration's `end_lineno` from it. In
   vanilla order that line is read at the reduction, after the closing `}`.

The full diff for one dialect is about 70 lines. Excerpt:

```diff
-	|	T_WHILE '(' expr ')' while_statement
-			{ $$ = zend_ast_create(ZEND_AST_WHILE, $3, $5); }
+	|	'(' expr ')' T_WHILE while_statement /* encrypted-execution: grammar-scrambled */
+			{ $$ = zend_ast_create(ZEND_AST_WHILE, $2, $5); }
-	|	T_RETURN optional_expr ';'		{ $$ = zend_ast_create(ZEND_AST_RETURN, $2); }
+	|	optional_expr T_RETURN ';' /* encrypted-execution: grammar-scrambled */
+			{ $$ = zend_ast_create(ZEND_AST_RETURN, $1); }
 if_stmt_without_else:
-		T_IF '(' expr ')' statement
+		T_IF statement '[' expr ']' /* encrypted-execution: grammar-scrambled */
 			{ $$ = zend_ast_create_list(1, ZEND_AST_IF,
-			      zend_ast_create(ZEND_AST_IF_ELEM, $3, $5)); }
+			      zend_ast_create(ZEND_AST_IF_ELEM, $4, $2)); }
```

The choice is drawn after every lexical draw, from its own RNG stream
(`"grammar:" + SCRAMBLE_GRAMMAR_SEED`) or, without that seed, from the main
stream. With the option off, a seed therefore yields byte-for-byte the dialect
it yielded before (§7). The token map records the choice as
`"@grammar.<construct>": "<variant>"` entries. The transformer reads them; the
`zend_API.c` translator and the entrypoint's fingerprint ignore them.

### 3.2 One scanner rule

The grammar rewrite needs one addition to the scanner: a line directive.

```
<ST_IN_SCRIPTING>"/*@line "[0-9]{1,9}"*/" {
	CG(zend_lineno) = (uint32_t) ZEND_STRTOL(yytext + 8, NULL, 10);
	RETURN_OR_SKIP_TOKEN(T_COMMENT);
}
```

To vanilla PHP and to the tokenizer this is an ordinary comment. The
transformer uses it to keep line numbers when it moves code (§5.2).

### 3.3 Build and regeneration

`bison` is installed in the image's final stage. The vanilla build of the PHP
source tree keeps pristine copies (`zend_language_parser.{y,c,h}.orig`) and
bison's list of precedence-resolved conflicts for the vanilla grammar
(`zend_language_parser.resolved.orig`). `ee-build-dialect` runs in four
steps.

1. Reset the `.y` and run the scrambler.
2. Regenerate `zend_language_parser.c` with bison.
3. Check that:
   - bison reports no conflicts. PHP's grammar declares `%expect 0`, so any
     conflict is already a hard error;
   - no precedence-resolved conflict exists that the vanilla grammar does not
     have (§4.2);
   - the token-number enum in the regenerated header is identical to the
     vanilla one, and the vanilla header is kept, so no other object depends
     on the new parser.
4. Recompile only the parser object, in parallel with the scanner, and relink.

The dialect build's own self-test then requires two results:

- a probe transformed lexically only (vanilla statement order) must be
  rejected;
- the fully transformed probe must run.

The entrypoint repeats the rejection check on every start.

Two alternatives were considered and rejected:

- **Pre-generating parsers at image build time** and choosing one per
  container would shorten the per-container build by the bison run
  (0.24 s). The same applies to all 49,152 grammars. But the image
  would then hold every grammar, and the choice would come from a list
  visible in the image.
- **A table-driven runtime permutation** (one grammar that accepts every
  order, with the order checked in the actions) would make the grammar
  ambiguous. It would also stop being a different language: vanilla order
  would still parse.

Regenerating per container keeps the dialect secret the same way the lexical
build does. Only the chosen grammar exists, in a root-only build tree.

## 4. Which permutations, and why only these

### 4.1 Invariant: the AST is unchanged

Only symbol positions change, never which symbols a rule has or what its action
computes. Every `$N` is renamed consistently, so each action receives the
same values. The one change to an action is the `end_lineno` assignment
(§3.1), which restores the vanilla value. Evidence: PHP's own language tests
(`Zend/tests`, `tests/lang`, `ext/tokenizer/tests`; the run's `list.txt`
records the archive-dependent total) compiled
under vanilla and under the dialect give identical opcache dumps, apart from
tests that do not parse in vanilla PHP either (§7).

### 4.2 Proof obligation: LALR(1), no new conflicts

PHP's grammar declares `%expect 0`, so bison fails on any shift/reduce or
reduce/reduce conflict that precedence does not resolve. That is not enough.
A permutation can create a *new* conflict that an existing `%left`/`%right`/
`%nonassoc` declaration resolves silently, and that would change how some
programs parse. The check therefore also compares bison's
`--report=state,solved` list of "Conflict ... resolved as ..." lines with the
vanilla grammar's. Rule numbers and states are stable because the rewrite adds
no rules in the middle of the file. A grammar passes only if

* bison exits successfully under `%expect 0` (no unresolved conflicts), and
* its set of precedence-resolved conflicts is a subset of vanilla's (2,175 lines).

`engine/tests/grammar-conflicts-test.sh` checks this for **every** grammar a
seed can produce. It enumerates the mixed-radix index space 0..49,151, patches
the `.y`, runs bison and diffs the resolved set. It runs sharded in CI
(`.github/workflows/grammar-conflicts.yml`), and the dialect build repeats the
check for the grammar it actually builds. Control cases: the vanilla grammar
passes; a known-conflicting variant (`if=CKB`, admitted only with
`EE_GRAMMAR_EXPERIMENT=1`) is detected.
Result: **all 49,152 grammars pass**. The full run takes about 26 minutes
on 14 cores (about 0.44 CPU-seconds per grammar).

### 4.3 How the table was chosen

Every permutation of every construct's segments was tried with bison
(`EE_GRAMMAR_EXPERIMENT=1` admits any permutation for this purpose). A
variant is in the table only if it meets three conditions:

1. **no conflicts**, alone and together with every other construct's
   variants (§4.2). Examples of rejected variants:
   - postfix `if` (`statement if (cond)`): conflicts with
     `if (a) if (b) x; else y;` and with expression statements;
   - `if` with the condition before the keyword (`CKB`): after an `if`, a
     `(` can start the next `elseif` (`(cond) elseif ...`) or a new expression
     statement (`(expr);`), one token of lookahead cannot tell (bison's
     counterexample). `while` as `CKB` has no `elseif` and is fine; bracketed
     (`CKB[`) it conflicts with destructuring (`[$a] = ...`);
   - anonymous classes with `implements` last: shift/reduce on `,` inside
     an argument list;
2. **not vanilla order.** Vanilla order is never a choice, so code in vanilla
   order is always rejected;
3. **vanilla-ordered code must not parse in the dialect.** This excludes
   variants that turn one valid program into another valid one:
   - swapping `foreach`'s key and value (`as $v => $k`);
   - permuting the three clauses of a `for` header;

   These would run injected vanilla code with silently different semantics
   instead of rejecting it.

### 4.4 Entropy

| Construct | Vanilla | Variants | Choices |
|---|---|---|---|
| if (+ elseif) | `KCB` | `KBC`, `KCB[`, `KBC[` | 3 |
| alt-syntax if (+ elseif) | `KCOB` | `KOCB`, `KOBC` | 2 |
| while | `KCB` | `KBC`, `CKB`, `KCB[`, `KBC[` | 4 |
| do-while | `KBWCE` | `KWCBE`, `KCBWE` | 2 |
| for | `KHB` | `KBH`, `HKB` | 2 |
| foreach (2 rules) | `KHB` | `KBH`, `KHB[` | 2 |
| switch | `KCL` | `KLC`, `KCL[` | 2 |
| match | `KCL` | `KLC`, `CKL` | 2 |
| try | `KBLF` | `KLFB`, `KBFL` | 2 |
| catch | `KCB` | `KBC`, `KCB[` | 2 |
| function | `PRB` | `BPR`, `RPB[` | 2 |
| method | `PRB` | `PBR`, `RPB[` | 2 |
| closure | `PURB` | `UPRB`, `BURP[` | 2 |
| class / interface / enum (4 rules) | `EIB` | `BEI`, `BIE` | 2 |
| return | `KXE` | `XKE` | 1 |

Letters: `K` keyword, `C` condition, `B` body, `H` header, `L` list (case,
arm, catch), `F` finally, `W` `while`, `E` terminator or `extends`, `I`
`implements`, `P` parameters, `R` return type, `U` `use`, `X` expression,
`O` `:`.

3 x 2 x 4 x 2^11 = **49,152 grammars = 15.58 bits**, on top of the lexical
dialect. In absolute terms this is small next to the lexical layer, which
re-spells about 120 lexemes independently. The grammar layer is a
different *kind* of secret, not a large one. §8 discusses what it buys and
what it does not.

## 5. Mechanism: the transformer

### 5.1 Approach

The transformer already tokenizes the source with PHP's own tokenizer
(`token_get_all(..., TOKEN_PARSE)`, so the vanilla parser decides what is a
keyword) and maps every token to its dialect spelling. The grammar pass is a
**token-level structural rewriter** (`GrammarRewriter` in
`engine/transformer/transform.php`) over the same token stream. It has these
parts:

* a recursive-descent recognizer for statements and declarations, deep enough
  to find the components of the fifteen constructs. It covers blocks,
  `if`/`elseif`/`else` chains (brace and alternative syntax), loops, `switch`
  (with ternary-aware case labels), `try`/`catch`/`finally`, `declare`,
  namespaces, functions, classes, traits, interfaces, enums, attributes,
  property hooks, closures, `match` and anonymous classes inside
  expressions, `goto` labels, `__halt_compiler`;
* an assembler that emits each construct's components in the dialect order,
  each carrying its own leading trivia (comments, docblocks, whitespace);
* an emitter that inserts `/*@line N*/` before a token whose original line
  differs from the line the parser would otherwise count (§5.2).

Pretty-printing an AST (for example with nikic/php-parser) was rejected
because it loses comments, layout and every line number unless all of them
are re-threaded. It would also add a third-party dependency to the trusted
transform path. The token rewriter keeps every byte of the original except
the moved components' order and the inserted directives. Source that does not
parse in vanilla PHP is left in vanilla order: it is an error under either
grammar, and a "best effort" restructuring of invalid code could turn it into
something that runs. One exception: a `CompileError` raised by a parser
action (`static` on a parameter, for instance) means the structure did parse.
That code is restructured and fails with vanilla PHP's message.

### 5.2 Line numbers

Lines are observable: `__LINE__`, warnings, exceptions and traces,
`Reflection*::getStartLine()/getEndLine()`, opcache dumps. Moving a body in
front of its condition moves tokens across lines. Three rules keep every line
identical:

1. **Token lines.** The emitter tracks the line the scanner will be on. Before
   any token whose original line differs, it emits `/*@line N*/`, which the
   dialect's scanner turns into `CG(zend_lineno) = N` (§3.2). Directives are
   never emitted inside strings, heredocs or inline HTML, or before an open
   tag.
2. **Lookahead lines.** Some line numbers in the AST are not those of a token.
   They are `CG(zend_lineno)` at the moment of a reduction, which is the line
   of the *lookahead* token:
   - a list node's line is capped by it (`zend_ast_create_list`);
   - a closure's start line comes from the token after `function`;
   - an arrow function's end line is that of the token after its body.

   In vanilla order the lookahead after a component is its vanilla follower.
   In the dialect it is the first token of the next component. That token is
   always a keyword or a punctuator whose own line the AST never records, so
   the transformer gives it the vanilla follower's line. Example: in `XKE`,
   the moved `return` keyword gets the line of the `;` it replaces as
   lookahead, so `return fn() =>\n 1;` keeps the arrow function's end line.
3. **Declaration end lines.** These come from `ee_end_lineno` (§3.1). The end
   of the file gets a final directive, so the main script's line range is the
   vanilla one.

The regression case `difftest/cases/grammar_lines.php` checks `__LINE__` in
every construct, exception lines, warning lines, reflection start/end lines
of functions, methods, closures and classes, doc comments, heredocs, inline
HTML and alternative syntax. The opcode differential over PHP's tests checks
every op_array's line range.

### 5.3 Lexer-mode safety, comments, HTML

* A component that ends in a close tag (`?>` followed by HTML) and is not
  emitted last is terminated with the dialect's `;`. The `?>` and the HTML
  that followed it move behind the construct, so HTML output order is
  unchanged.
* A `//` or `#` comment that ended at a close tag and is now followed by code
  becomes a `/* */` comment with the same line count.
* Docblocks stay attached to their declaration. They belong to its prefix,
  which never moves, so `getDocComment()` is unchanged.
* A class named `Enum` at the end of a moved construct gets an empty
  statement after it, so the scanner's `enum` lookahead does not fire.
* Heredocs and nowdocs move as single components. Their bodies are never
  touched.

### 5.4 Composition

The grammar pass runs on the output of the lexical pass. It moves tokens that
are already spelled in the dialect, and it emits the dialect's `[`/`]` and
`;`. With `SCRAMBLE_OPEN_TAG` the open tags are ordinary tokens to it.
`WORDPRESS_CONFIG_EXTRA`, PEAR and pecl are transformed through the same entry
point, so they need nothing extra.

## 6. Costs (measured at grammar-layer introduction)

These are retained dated measurements on PHP 8.5.14 (Debian trixie image,
aarch64, Docker Desktop on a 14-core host), not performance claims for a new
source head or runner. Each figure was the mean of three runs after a warm-up.

| | grammar off | grammar on | cost |
|---|---|---|---|
| per-container dialect build (`ee-build-dialect --scanner-opt O1`), 4 CPUs | 4.25 s | 4.58 s | +0.33 s (+8 %) |
| the same, 1 CPU | 9.86 s | 12.35 s | +2.5 s (+25 %) |
| bison on the patched grammar (with `--report=state,solved` for the check) | — | 0.24 s | |
| transform of WordPress 7.2 core, 1,685 files, one process | 1.22 s | 2.68 s | +1.46 s (+120 %) |
| interpreter at run time | | | not measured: same AST, same opcodes, opcache as before, so no steady-state cost is expected — that is an inference from opcode identity, not a latency measurement |

With several cores the cost is small: bison runs before the compile, and the
parser object compiles in parallel with the scanner (at `-O1`, like the
scanner, in the per-container build). On one core the parser compile is
serial. The transformer's grammar pass is a second walk over the token stream
(matching brackets, recognizing statements, emitting directives). It roughly
doubles the transform time, which is paid once at container start. Directives
are only emitted where a moved component changes the line, so unmoved code
gets none.

## 7. Validation

* **Exhaustive conflict check** over all 49,152 grammars (§4.2):
  `engine/tests/grammar-conflicts-test.sh`, sharded in CI.
* **Flag off is a no-op**: `engine/tests/flag-off-identity-test.sh` compares
  the scrambler (map, scanner, `zend_API.c`) and the transformer against the
  published main image, for several seeds and factor sets. With the flag on,
  the token map is the flag-off map plus only `@grammar.*` entries, and the
  scanner only gains the directive rule.
* **Toys and regression corpus** (`difftest/cases`), byte-identical to
  vanilla over many grammar seeds (`engine/tests/grammar-test.sh`, CI: 3 seeds
  per job; locally: 8 seeds).
* **PHP's language tests** (`difftest/zend-diff.sh`) with grammar on, runtime
  and opcode dumps. Every mismatch is a test that does not parse in vanilla
  PHP either. These are listed in `zend-known-divergences-8.5-grammar.txt`
  with a category each. Which syntax-error tests diverge depends on the
  grammar seed, so zend-diff also accepts, mechanically, a test whose vanilla
  output is a parse error and where every differing line on both sides is a
  parse error message.
* **Error messages** (§8.1): `engine/tests/grammar-errors-test.sh` runs about
  30 attack probes against a grammar-on build and a control build that keeps
  vanilla messages.
* **Negative**: lexical-only code, in vanilla statement order and dialect
  spelling, is rejected (build self-test, entrypoint self-check,
  `grammar-test.sh`).
* **Control**: the same lexical-only file runs under the grammar-off dialect
  of the same lexical seed.
* **Cross-container**: two containers with the same `SCRAMBLE_SEED` and
  different `SCRAMBLE_GRAMMAR_SEED` have identical spellings and different
  grammars. Each runs its own code and rejects the other's.
* **WordPress 7.2** (`encrypted-execution/wordpress`, `latest/php8.5/apache`)
  now enables lexical scrambling, secret open tags and grammar scrambling by
  default. Its current PR gate covers install/front-page/post/REST/admin
  bodies, inline and file `WORDPRESS_CONFIG_EXTRA` through Apache, non-Apache
  startup and later `docker exec`, plugins, planted-injection probes,
  cross-container rejection and restart. A 40-seed test requires 120 grammar-on
  file checks and 120 exact grammar-off controls, and the weekly three-way
  differential exercises six plugins over exactly 50 routes. The earlier
  grammar-introduction run recorded 1,685 transformed files and 1,298 files
  with line directives; those are archived measurements, not current run totals.
  That 1,685 is a different denominator from the 1,684 archived PHP files
  (1,172 restructured grammar-on) in the paper's original independent
  WordPress 7.2 experiment (`paper/main.tex`, version 1.0 DOI
  10.5281/zenodo.25582268): separate runs, separate measurement sets, not to
  be conflated. No 1,686-file WordPress count appears in this repository's
  paper or docs.

## 8. Limits

* **Expression statements are not scrambled.** A payload that uses no
  scrambled construct (`system($_GET['c']);`) is stopped by the lexical layer
  alone. Scrambling expression syntax (argument order, operator fixity) runs
  into the same constraints as §4.3 rule 3, and much harder ones. Calls and
  operators are where vanilla-ordered code most easily stays valid with
  another meaning.
* **Error messages** are an oracle on the grammar when an attacker can see
  them. See §8.1.
* **Small space.** 15.58 bits, versus the lexical layer's hundreds. The gain
  is in kind: a second, independent secret at another layer.
* **Constructs not covered**, with reasons:
  - **arrow functions**: the body is an expression, so it is not delimited.
    Moving it before the parameters conflicts with the expression grammar;
  - **anonymous classes**: `implements A, B` last conflicts with the `,` of
    an argument list;
  - **`declare`**: a mid-rule action must run (encoding, ticks) before the
    body is parsed;
  - **`echo`, `global`, `static`, `unset`, `break`, `continue`, `goto`,
    `const`, properties, case labels, `use`/`namespace`**: either one
    component (nothing to permute) or a permutation that conflicts or keeps
    vanilla code valid (§4.3);
  - **`for` and `foreach` headers internally** and **`elseif`/`else`
    ordering**: see §4.3 rule 3.
* **Invalid vanilla code stays in vanilla order** (§5.1). It is an error
  either way, but the dialect reports it at a different place.
* **Runtime-generated vanilla code** (`eval` of vanilla strings,
  `var_export` caches, phar stubs built by vanilla PHP) fails, exactly as with
  the lexical layer. The engine's own runtime compiles are expressions (§9),
  which grammar scrambling does not touch.

### 8.1 Error messages

The php images ship no `php.ini`, so `display_errors` is effectively on, and
a parse error is printed to whoever sent the code (with a scrambled grammar,
no longer: see the end of this section). Vanilla bison messages leak twice:

1. **The expected-token list spells the grammar.**
   `syntax error, unexpected token "{", expecting "return"` names the token
   the scrambled rule wants next, so one probe per construct reads out its
   order.
2. **Tokens are named by their vanilla names.** `unexpected token "if"` for
   a dialect token translates the dialect: the attacker learns the spelling
   of every keyword they can make the parser trip on.

With `SCRAMBLE_GRAMMAR` on, the scrambler also switches the parser to
`%define parse.error custom` with its own `yyreport_syntax_error`
(`grammar::hide_error_details` in `engine/scrambler/src/grammar.rs`). The
message is still a `ParseError` with its line,
`syntax error, unexpected <X>`, but:

* there is no `, expecting ...` list;
* a keyword or punctuation token is named by its **dialect** spelling, the
  text the scanner matched (`unexpected token "^:%"`). The attacker wrote
  that text, so it tells them nothing.

Token classes (`identifier`, `variable`, `integer "1"`,
`double-quoted string "x"`, `end of file`) keep their vanilla wording,
because they do not depend on the dialect. With grammar scrambling off,
nothing changes: the patch is applied only with `--grammar`, and grammar-off
builds stay byte-identical (`flag-off-identity-test.sh`).
`EE_GRAMMAR_KEEP_EXPECTED=1` at build time keeps vanilla messages. It exists
only as the test control.

**Measured** (`engine/tests/grammar-errors-test.sh`, which runs
`grammar-attack.php` inside the image). The target dialect and six reference
dialects share one spelling; the attacker knows the spelling, the construct
table and the transformer.

| Attack (probes) | Vanilla messages (control) | Shipped (hidden) |
|---|---|---|
| Messages with an expected-token list | 35 of 37 | 0 of 37 |
| Decode: dialect token named by its vanilla name (8) | 8 of 8 | 0 of 8 |
| Fingerprint: one vanilla-order probe per construct, compared with the references (14) | 10.58 of 15.58 bits | 7.58 of 15.58 bits |
| Prefix oracle: candidate order + a sentinel line `1 1` (15) | 14 of 14 constructs | 14 of 14 constructs |

So hiding the list closes the single-probe readout and the vanilla-name
translation, and it lowers what a fixed set of probes learns. On its own it
does **not** stop an adaptive attacker who sees error lines. Hiding the
`unexpected <X>` part would not help either:

* **The line number is a prefix-acceptance oracle.** Render a construct in a
  candidate order and append a line that is always a syntax error. If the
  error is reported on that line, the candidate parsed. That takes at most
  Σ(n−1) = 17 probes for all fourteen constructs, whatever the message says.
* **The token still carries information.** Which token is unexpected, and
  where, differs between grammars. That is the 7.58 bits the fingerprint
  still gets.

**So, with a scrambled grammar, parse errors are not shown to the client.**
When the dialect has a scrambled grammar, the entrypoint writes
`conf.d/zz-encrypted-execution-grammar.ini` with `display_errors = Off`.
Errors still go to the log (`log_errors = On`, the image's
`encrypted-execution-logging.ini`), where they are a detection signal: code
written for another dialect, or vanilla code, fails to parse. Grammar-off
containers are not touched. `EE_DISPLAY_ERRORS=on` (or another explicitly
recognized true value) keeps PHP's setting for debugging and logs a warning.
False and unrecognized values leave `display_errors = Off`; an unrecognized
non-empty value also logs a warning. The `zz-` file sorts after the usual conf.d
files, so a `php.ini` or an ordinary conf.d file does not turn display back on.

Measured over HTTP (`grammar-errors-test.sh`): the running container's own
dialect, and an attacker who knows its spelling, drops the 17 prefix probes
into the served tree and reads only the responses.

| | display_errors Off (default with the grammar) | `EE_DISPLAY_ERRORS=on` (control) |
|---|---|---|
| Responses carrying an error | 0 of 17 | 17 of 17 |
| Oracle hits (sentinel line reached) | 0 | 8 |
| Constructs recovered | the same as guessing with no probe at all | 14 of 14 |
| Parse errors in `docker logs` | 17 of 17 | 17 of 17 |

The oracle remains for anyone who can read the logs or run `php` in the
container. They are inside the trust boundary already.

**Remaining lexical leak (not grammar).** The scanner's own bracket checks,
`Unmatched '}'` and `Unclosed '(' on line N`, name the vanilla bracket and
not the dialect one. They print the bracket mapping of the lexical layer.
They are in `zend_language_scanner.l`, not the parser, so they are outside
this change. With a scrambled grammar, `display_errors = Off` hides them as
well. Without one, they stay visible.

## 9. The engine's own runtime compiles

The grammar only covers statements and declarations. These are the places
where Zend compiles PHP source at run time:

| Site | Source compiled | Grammar impact |
|---|---|---|
| `zend_API.c`: internal-function default values (`zend_get_default_from_internal_arg_info`) | a constant expression | none: an expression (already translated lexically by the scrambler's `zend_API.c` patch) |
| `eval()` (`zend_eval_stringl`, `ZEND_INCLUDE_OR_EVAL`) | user string | same as lexical: vanilla strings are rejected; strings built from transformed code work |
| `assert()` with a string | removed in PHP 8 (`assert()` no longer evaluates strings) | — |
| `create_function()` | removed in PHP 8 | — |
| `php -r`, `-B`/`-R`/`-E` (CLI) | command-line code | in the dialect, like the lexical layer: vanilla `-r` code is rejected |
| `php -a` (interactive shell) | typed code | in the dialect: vanilla input is rejected (phpdbg is not built in these images) |
| PEAR / pecl (`/usr/local/lib/php`) | files | transformed by the entrypoint like the app (`pear`/`pecl` tests pass with grammar on) |
| phar stubs | files inside archives | as with the lexical layer: archives built by vanilla PHP carry a vanilla stub and do not run; the image's `phar.phar` is not rebuilt with the dialect |

## References

* A. Gore et al., *Polymorphic Code Translation Systems and Methods*, US
  10,733,303.
* G. S. Kc, A. D. Keromytis, V. Prevelakis, *Countering Code-Injection
  Attacks with Instruction-Set Randomization*, ACM CCS 2003.
* P. Larsen et al., *SoK: Automated Software Diversity*, IEEE S&P 2014.
* encrypted-linux: per-build syscall numbers and argument-register
  permutation, `github.com/encrypted-execution/encrypted-linux`.

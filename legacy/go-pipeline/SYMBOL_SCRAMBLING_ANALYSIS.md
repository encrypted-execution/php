# Symbol Scrambling Analysis - Why It's Not Feasible

> **CORRECTION (2026-12-19).** This conclusion is wrong. It describes the
> failure of *one* approach — permuting the `TOKENS` character class — not a
> limit of PHP. Symbol scrambling, **including curly braces and string
> interpolation**, works when done by *per-rule lexeme replacement* (the same
> mechanism keyword scrambling always used), with self-delimiting, prefix-free
> lexemes and the interpolation/var-offset sub-lexer states left intact.
> Validated with byte-identical output in
> `encrypted-execution/scrambled-php/` (see its `docs/symbol-scrambling.md` and
> `RESULTS.md`). The only genuine special case is the `<?php` open tag, which is
> recognised by a hard-coded C check in the inline-HTML fast path and needs a C
> patch rather than a grammar edit. Keep the text below as a record of the
> dead-end approach.

This document explains why symbol scrambling at the lexer level is incompatible with PHP.

## Executive Summary

**Conclusion**: Symbol scrambling cannot be implemented at the lexer level without breaking PHP's grammar.

**Recommendation**: Disable symbol scrambling. Keyword scrambling alone provides sufficient obfuscation.

## Background

The goal was to extend PHP's encrypted execution to scramble not just keywords (like `if`, `class`, `function`) but also structural symbols (like `;`, `,`, `[`, `]`, etc.) for additional obfuscation.

## Approach

Symbol scrambling modifies the `TOKENS` line in PHP's lexer (`zend_language_scanner.l`):

```
TOKENS [;:,.|^&+-/*=%!~$<>?@\[\]{}()]
```

This line defines which characters PHP's lexer recognizes as single-character tokens. By changing these characters, we attempt to scramble the symbols.

## Failed Attempts

### Attempt 1: Scramble All Symbols

**What we tried**: Scramble all symbols including brackets, operators, and separators.

**Result**: FAILED

**Why**: Array access syntax broke:
- `$array['key']` requires `[` and `]` to be recognized by the lexer
- Scrambling `[` to `~` creates `$array~'key'~` which PHP doesn't understand
- The lexer has hard-coded support for `[` `]` that can't be changed

### Attempt 2: Exclude Brackets

**What we tried**: Remove `(`, `)`, `[`, `]`, `{`, `}` from scrambling.

**Why**:
- `(` `)` needed for function calls
- `[` `]` needed for array access
- `{` `}` needed for string interpolation

**Result**: FAILED

**Why**: Multi-character operators broke:
- `===` became `;;;` (not recognized)
- `&&` became `,,` (not recognized)
- `||` became `==` (WRONG operator!)
- `++`, `--`, `->`, `+=`, `-=`, etc. all broke

### Attempt 3: Exclude Multi-Character Operator Components

**What we tried**: Remove `=`, `&`, `|`, `!`, `-`, `+`, `^`, `%` from scrambling.

**Why**: These form multi-character operators:
- `=` forms: `==`, `===`, `!=`, `!==`, `<=`, `>=`, `=>`, `+=`, `-=`, etc.
- `&` forms: `&&`, `&=`
- `|` forms: `||`, `|=`
- etc.

**Remaining symbols**: `;`, `,`, `@`, `~`

**Result**: FAILED

**Why**: String interpolation broke!

### Attempt 4: Minimal Set (`;`, `,`, `@`, `~`)

**What we tried**: Scramble only symbols that:
1. Don't form multi-character operators
2. Aren't brackets
3. Aren't part of alternative syntax

**Test code**:
```php
<?php
$name = "World";  // ; scrambled to @
echo "Hello {$name}";  // Still ; scrambled to @
?>
```

**Result**: FAILED

**Error**: `Parse error: syntax error, unexpected string content "@", expecting "~" or "@"`

**Why**:
- String interpolation `{$name}` has special parsing rules
- PHP's parser expects specific tokens after `{$var}`
- Modifying the TOKENS line affects token recognition in ALL contexts
- Even though `{` and `}` aren't scrambled, the parser's expectations for other tokens are broken

## Root Cause Analysis

### How PHP's Lexer Works

1. **TOKENS Line**: Defines a character class of single-character tokens
2. **Lexer**: Uses this to recognize which characters are tokens vs. part of identifiers
3. **Parser**: Has grammar rules that expect specific tokens in specific contexts

### The Problem

When we modify the TOKENS line:
- We change what the lexer recognizes as tokens
- This affects EVERY parsing context, not just top-level code
- String interpolation, array access, and other special contexts have specific grammar rules
- These rules expect certain tokens to exist and behave in certain ways
- Changing the token set breaks these implicit expectations

### String Interpolation Example

Normal PHP:
```php
"Hello {$name}"
```

How it's parsed:
1. Lexer sees `"` - enters string mode
2. Sees `{` - enters interpolation mode
3. Parses `$name` as variable
4. Sees `}` - expects to return to string mode
5. Continues parsing string content
6. Sees `"` - ends string

With scrambled symbols (`;` → `@`):
1. Same through step 4
2. After `}`, parser's grammar expects certain tokens
3. But the token set has changed!
4. Parser gets confused about what tokens are valid
5. Parse error occurs

## Technical Constraints

### Hard-Coded Lexer Behavior

These cannot be changed:
- Array access: `$array[...]`
- String interpolation: `"text {$var} more"`
- Function calls: `func(...)`

### Multi-Character Tokens

These are recognized as SINGLE tokens:
- `===` (identical)
- `!==` (not identical)
- `&&` (logical AND)
- `||` (logical OR)
- `++` (increment)
- `--` (decrement)
- `->` (object operator)
- `=>` (array pair)
- And many more...

Cannot scramble their components without breaking them.

### Parser Grammar Rules

PHP's parser has hundreds of grammar rules that expect:
- Specific tokens in specific positions
- Certain character classes to exist
- Token precedence and associativity
- Context-dependent parsing (strings, heredocs, comments)

Changing the token set violates these expectations.

## Alternatives Considered

### Option A: Operator-Level Scrambling

Instead of scrambling `=` character, scramble `===` operator as a whole.

**Problem**: Would require modifying:
- Every grammar rule in the parser
- Token definitions for all multi-character operators
- Precedence and associativity tables
- Extremely complex with high risk of breaking PHP

### Option B: AST-Level Transformation

Transform the Abstract Syntax Tree after parsing but before code generation.

**Problem**:
- Requires understanding PHP's internal AST format
- Still can't change syntax that's hard-coded in lexer
- Would be language-version specific

### Option C: Source-Level Transformation Only

Keep lexer unchanged, only transform PHP source files.

**Problem**:
- Can only scramble keywords (already done)
- Cannot touch symbols since they must match lexer expectations
- This is what we currently do!

## Recommendation

**Keep keyword scrambling only. Do NOT attempt symbol scrambling.**

### Why Keyword Scrambling Works

Keywords like `if`, `class`, `function` are:
- Multi-character tokens recognized by name
- Can be remapped without breaking grammar
- Not context-dependent (same everywhere)
- Don't affect operator parsing or string handling

### Security Analysis

Keyword scrambling alone provides:
- Obfuscation of code structure
- Prevention of syntax highlighting
- Difficulty in reverse engineering logic
- Protection against automated code analysis

Adding symbol scrambling would:
- Break PHP functionality
- Provide minimal additional obfuscation
- Create maintenance nightmares
- Risk subtle parsing bugs

## Test Results

All tests conducted on branch `archis/fix-symbols`:

1. ✅ Keyword scrambling works perfectly
2. ❌ Full symbol scrambling breaks array access
3. ❌ Excluding brackets breaks multi-char operators
4. ❌ Excluding operators breaks string interpolation
5. ❌ Even minimal symbol set breaks parsing

## Conclusion

Symbol scrambling at the lexer level is **fundamentally incompatible** with PHP's architecture. The tight coupling between:
- Lexer token recognition
- Parser grammar rules
- Special syntax (strings, arrays, objects)

means that any change to the token set breaks something.

**Final recommendation**: Document this analysis and do not pursue symbol scrambling further.

## Files Modified During Investigation

Branch: `archis/fix-symbols`

- `dictionaryHandler.go` - Tested various symbol sets
- `transform-php.py` - Improved string handling
- `run-scrambler.sh` - Controlled symbol scrambling flags
- Test files demonstrating each failure mode

## Credits

Analysis conducted through iterative testing and debugging.
All approaches attempted and documented for future reference.

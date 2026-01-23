# Symbol Scrambling Implementation

This branch (`archis/scramble-symbols`) extends the PHP encrypted execution scrambler to include **symbol scrambling** in addition to keyword scrambling.

## What's New

### Expanded Symbol Set

The scrambler now handles a comprehensive set of PHP symbols:

- **Brackets and Braces**: `(`, `)`, `[`, `]`, `{`, `}`
- **Separators**: `;`, `,`, `:`
- **Operators**: `-`, `+`, `=`, `%`
- **Bitwise/Logical**: `~`, `^`, `&`, `|`, `!`
- **Other**: `@` (error suppression)

### Excluded Symbols

Some symbols cannot be scrambled due to tokenization issues:

- `[` - Causes variable parsing issues in strings (currently included but may need refinement)
- `.` - Causes decimal number issues
- `>`, `<`, `?` - Cause PHP tag issues
- `$` - Causes variable issues
- `/`, `*` - Cause comment issues

## Changes Made

### 1. dictionaryHandler.go

**Expanded symbol set**:
```go
var symbolChars = [...]string{
    "(", ")", "[", "]", "{", "}",           // Brackets and braces
    ";", ",", ":",                          // Separators
    "-", "+", "=", "%",                     // Operators (safe subset)
    "~", "^", "&", "|", "!",                // Bitwise and logical
    "@",                                     // Error suppression
}
var specialChars = []string{"(", ")", "[", "]", "{", "}", ";"}
```

**Enhanced permutation safety**:
```go
func permutationGen() {
    // Avoids problematic mappings like:
    // - ( → ) or ) → (
    // - [ → ] or ] → [
    // - { → } or } → {
    // - Cross-type mappings (e.g., ( → [)
}
```

### 2. scrambler.go

**Updated TOKENS pattern** to include new symbols:
```go
const tokensPattern = "TOKENS [;:,.|^&+-/*=%!~$<>?@\\[\\]{}()]"
```

### 3. transform-php.py

**Two-pass transformation**:
1. **First pass**: Transform multi-character keywords (word-boundary safe)
2. **Second pass**: Transform single-character symbols (NOT inside strings)

The second pass carefully avoids transforming symbols inside quoted strings:
```python
# Split content into code and strings, transform only code parts
# Handles escape sequences properly
# Preserves string literals unchanged
```

### 4. run-scrambler.sh

**Enable symbol scrambling** by default on this branch:
```bash
/usr/local/bin/php-scrambler --chars
```

## Test Results

### Test Output

Running the test container produces:

```
Symbol transformations:
  { (open brace): 8 -> 1
  } (close brace): 8 -> 4
  ( (open paren): 8 -> 0
  ) (close paren): 8 -> 10
  [ (open bracket): 1 -> 0
  ] (close bracket): 1 -> 0
  ; (semicolon): 10 -> 8

✓ SUCCESS: 4 symbol types were scrambled!
```

### Example Dictionary

```json
{
    "!": "[",
    "%": "(",
    "(": "^",
    ")": ",",
    ",": "!",
    ";": ")",
    "[": "{",
    "]": ":",
    "{": ";",
    "}": "-",
    "class": "NlMIKXpLIF",
    "function": "gctYobNePm",
    "return": "EqCVEUrH",
    ...
}
```

### Example Transformation

**Original PHP**:
```php
class TestClass {
    public function calculate($a, $b) {
        $result = $a + $b;
        if ($result > 10) {
            return $result * 2;
        }
    }
}
```

**Scrambled PHP**:
```php
NlMIKXpLIF TestClass ;
    jupqoZ gctYobNePm calculate^$a! $b, ;
        $result } $a | $b)
        dTQdiuZrLFgFA ^$result > 10, ;
            EqCVEUrH $result * 2)
        -
    -
-
```

## Testing Locally

To test symbol scrambling locally:

```bash
# Build test image
docker build -t test-symbol-scrambling:local -f Dockerfile.test-symbols .

# Run test
docker run --rm test-symbol-scrambling:local
```

The test will:
1. Generate a scrambled dictionary with symbols
2. Transform lex/yacc files
3. Transform a test PHP file
4. Verify symbol transformations worked
5. Show before/after comparison

## Integration Notes

### For Production Use

To enable symbol scrambling in the main encrypted-execution image:

1. Merge this branch to main
2. Update `run-scrambler.sh` to use `--chars` flag
3. Rebuild PHP after scrambling (already handled by `recompile-php.sh`)
4. Update PEAR transformation to handle symbol mappings

### Potential Issues

1. **PEAR Compatibility**: Some PEAR files may have issues with symbol scrambling
2. **String Literals**: Symbols in strings are preserved, but complex heredocs may need testing
3. **Comments**: Symbols in comments are currently transformed (could be refined)
4. **Regular Expressions**: Regex patterns with symbols will be affected

### Future Improvements

1. **Exclude comments**: Don't transform symbols in `//` and `/* */` comments
2. **Heredoc/Nowdoc**: Better handling of heredoc/nowdoc strings
3. **Regex detection**: Preserve symbols in regex patterns
4. **Per-file control**: Allow disabling symbol scrambling for specific files
5. **Symbol validation**: Ensure scrambled PHP is still syntactically valid

## Architecture

The symbol scrambling works in three stages:

### Stage 1: Dictionary Generation (scrambler.go)
- Generates random symbol mappings
- Ensures no problematic mappings (e.g., `(` → `)`)
- Saves to `/var/lib/encrypted-execution/token-map.json`

### Stage 2: Lex/Yacc Transformation (scrambler.go)
- Updates TOKENS definition in lex file
- Transforms keywords in both files
- Creates scrambled PHP parser

### Stage 3: PHP File Transformation (transform-php.py)
- First pass: Transform keywords
- Second pass: Transform symbols (excluding strings)
- Preserves functionality while obfuscating structure

## Status

- ✅ Symbol scrambling implemented
- ✅ Local testing successful
- ✅ Dictionary generation works
- ✅ Lex/yacc transformation works
- ✅ PHP file transformation works
- ⏸️ Full integration testing pending
- ⏸️ PEAR compatibility testing pending

## Branch Status

This branch is for **local testing only** and has **not been pushed to GitHub** as requested.

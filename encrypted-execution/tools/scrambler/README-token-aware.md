# Token-Aware PHP Transformer

## Overview

The token-aware transformer uses PHP's built-in tokenizer (`token_get_all()`) to properly parse PHP code and transform it according to a dictionary mapping. Unlike simple text replacement, this transformer understands PHP grammar and preserves type declarations.

## Key Features

✅ **Type-Aware**: Preserves PHP type names in type declarations
✅ **Context-Sensitive**: Understands when keywords are used as types vs. code
✅ **Grammar-Correct**: Uses PHP's tokenizer for accurate parsing
✅ **Comprehensive**: Handles all PHP 7.4+ type declaration features

## What Gets Preserved

### Type Names in Type Declarations
```php
function foo(int $x, string $y, ?bool $z): float {
    // int, string, bool, float are NOT transformed
}
```

### Union Types (PHP 8.0+)
```php
function bar(int|float $num): string|null {
    // int, float, string, null are NOT transformed
}
```

### Property Types (PHP 7.4+)
```php
class Example {
    public int $id;          // int is NOT transformed
    private string $name;    // string is NOT transformed
}
```

### Special Type Keywords
```php
class Test {
    public function getSelf(): self {
        // self is NOT transformed
        return new self();  // self is NOT transformed
    }

    public static function getStatic(): static {
        // static is NOT transformed (return type)
        return new static();  // static is NOT transformed (class reference)
    }
}
```

### All Preserved Type Names
- Scalar types: `int`, `float`, `string`, `bool`
- Compound types: `array`, `object`, `callable`, `iterable`
- Special types: `void`, `mixed`, `never`, `null`, `false`, `true`
- Class references: `self`, `parent`, `static`
- Resource type: `resource`

## What Gets Transformed

- PHP keywords when used as code (not types)
- Operators and punctuation
- Variable names (only if in dictionary)
- String literals are preserved

## Usage

```bash
php token-aware-transformer.php <input-file> <output-file> <dictionary-json>
```

### Example

```bash
php token-aware-transformer.php \
    original.php \
    transformed.php \
    /var/lib/encrypted-execution/token-map.json
```

## Dictionary Format

The dictionary is a JSON file mapping original tokens to transformed tokens:

```json
{
    "function": "FUNC",
    "return": "RET",
    "if": "IF_KW",
    ";": "~",
    ",": "|"
}
```

**Note**: Type names (`int`, `string`, etc.) should NOT be in the dictionary, but if they are, the transformer will still preserve them in type contexts.

## How It Works

1. **Tokenization**: Uses `token_get_all()` to parse PHP into tokens
2. **Context Tracking**: Maintains state about function signatures, parameter lists, return types
3. **Type Detection**: Identifies when tokens appear in type declaration contexts
4. **Selective Transformation**: Only transforms tokens that are not in type positions

### Context States

- **Parameter List**: Between `function name(` and `)`
- **Return Type**: After `)` and `:`
- **Nullable Type**: After `?` in type context
- **Union Type**: After `|` in type context
- **Property Type**: After visibility modifier (`public`/`private`/`protected`)

## Implementation Details

### Special Token Handling

- **T_STRING**: Regular identifiers - checked for type context
- **T_STATIC**: Special keyword token - checked for type context separately
- **T_WHITESPACE/T_COMMENT**: Never transformed
- **Single chars**: Operators and punctuation - transformed if in dictionary

### Token Type Detection

The transformer checks:
1. Is this token in a type declaration context?
2. Is this token a PHP type name?
3. Is this token after `new` (class reference)?
4. Is this token a function/method name?

If any of these are true AND the token is a type name, it's preserved.

## Testing

Test file: `test-type-declarations.php` contains comprehensive examples.

Run tests:
```bash
php token-aware-transformer.php \
    test-type-declarations.php \
    output.php \
    test-dictionary.json
```

Verify type preservation:
```bash
grep -E "(int|string|bool|float|array)" output.php
```

## Comparison with Text Replacement

### Text Replacement (OLD - Broken)
```php
// Input
function foo(int $x): string { return "test"; }

// Output (BROKEN - type names scrambled!)
function foo(XYZ $x): ABC { return "test"; }
```

### Token-Aware (NEW - Correct)
```php
// Input
function foo(int $x): string { return "test"; }

// Output (CORRECT - type names preserved!)
FUNC foo(int $x): string { RET "test"~ }
```

## Limitations

- Requires PHP interpreter to test (uses `token_get_all()`)
- Only works with syntactically valid PHP
- Transformed code requires scrambled PHP interpreter to execute
- Does not handle edge cases in all possible PHP constructs

## Future Enhancements

- Support for intersection types (PHP 8.1+ `A&B`)
- Support for disjunctive normal form types (PHP 8.2+ `(A&B)|C`)
- Better handling of attributes (PHP 8.0+)
- Support for enum types (PHP 8.1+)

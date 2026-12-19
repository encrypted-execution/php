// php-scrambler: generate a per-build scrambled PHP dialect.
//
// Responsibilities (single source of truth for the dialect):
//   1. Decide a mapping  original-lexeme -> scrambled-lexeme  for each enabled
//      factor (keywords, operators, symbols, syntax).
//   2. Patch Zend/zend_language_scanner.l in place so the recompiled interpreter
//      recognises the scrambled lexemes (and no longer the originals).
//   3. Emit token-map.json, consumed by the PHP source transformer so that
//      application code is rewritten into the same dialect.
//
// Design notes:
//   * Keyword and multi-char-operator rules in the Zend scanner are ordinary
//     literal rules (`<ST_IN_SCRIPTING>"lexeme" { RETURN_TOKEN(...) }`). Renaming
//     the quoted lexeme is a pure, local substitution -- the exact mechanism that
//     keyword scrambling always used. Operators are no different; the previous
//     "symbol scrambling is impossible" conclusion came from trying to permute
//     the single-char TOKENS *character class* instead of renaming rules.
//   * Scrambled operator/symbol lexemes are built from a non-identifier alphabet
//     so they self-delimit against identifiers and variables ($obj->x has no
//     spaces; an alphanumeric replacement would merge into the variable name).
//   * No external crates: deterministic splitmix64 PRNG + hand-written JSON, so
//     the Docker build stage is a few seconds and dialects are reproducible from
//     a seed.

use std::collections::BTreeMap;
use std::collections::HashSet;
use std::fs;
use std::path::PathBuf;
use std::process::exit;

// ----------------------------------------------------------------------------
// PRNG: splitmix64, seeded from --seed (FNV-1a) or /dev/urandom.
// ----------------------------------------------------------------------------
struct Rng(u64);
impl Rng {
    fn from_seed(seed: &str) -> Rng {
        // FNV-1a 64-bit
        let mut h: u64 = 0xcbf29ce484222325;
        for b in seed.bytes() {
            h ^= b as u64;
            h = h.wrapping_mul(0x100000001b3);
        }
        Rng(h ^ 0x9e3779b97f4a7c15)
    }
    fn from_entropy() -> Rng {
        let bytes = fs::read("/dev/urandom").ok();
        let mut s: u64 = 0x243f6a8885a308d3;
        if let Some(b) = bytes {
            for (i, x) in b.iter().take(32).enumerate() {
                s ^= (*x as u64) << ((i % 8) * 8);
                s = s.wrapping_mul(0x100000001b3).wrapping_add(i as u64);
            }
        }
        Rng(s)
    }
    fn next_u64(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9e3779b97f4a7c15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58476d1ce4e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d049bb133111eb);
        z ^ (z >> 31)
    }
    fn below(&mut self, n: usize) -> usize {
        (self.next_u64() % (n as u64)) as usize
    }
}

// ----------------------------------------------------------------------------
// Lexeme generators.
// ----------------------------------------------------------------------------

// Alphabet for scrambled keyword lexemes: identifier-legal, starts with a letter.
const KW_FIRST: &[u8] = b"abcdefghijklmnopqrstuvwxyz";
const KW_REST: &[u8] = b"abcdefghijklmnopqrstuvwxyz0123456789";

// Alphabet for scrambled operator/symbol lexemes: non-identifier, self-delimiting.
// Excludes . $ / * & < > ? ( ) [ ] { } " ' \ #  (string/comment/tag/number/
// nesting/reference metacharacters) to avoid interacting with other lexer states.
const SYM_ALPHABET: &[u8] = b"@~!^%|+-=:;,";

fn gen_keyword_lexeme(rng: &mut Rng, used: &mut HashSet<String>) -> String {
    loop {
        // length 9-11, letter-first, guaranteed >=1 digit to dodge real words.
        let len = 9 + rng.below(3);
        let mut s = String::new();
        s.push(KW_FIRST[rng.below(KW_FIRST.len())] as char);
        for _ in 1..len {
            s.push(KW_REST[rng.below(KW_REST.len())] as char);
        }
        if !s.bytes().any(|b| b.is_ascii_digit()) {
            continue;
        }
        if used.insert(s.clone()) {
            return s;
        }
    }
}

// Symbol lexemes self-delimit against identifiers, but they can sit directly
// against EACH OTHER in whitespace-free source (e.g. `$a+-$b`). So the set of
// scrambled symbol lexemes (operators AND single-char symbols together) must be
// prefix-free: no lexeme may be a prefix of another, or re2c's longest match
// would swallow the boundary. `sym` is the running prefix-free registry.
fn gen_symbol_lexeme(
    rng: &mut Rng,
    used: &mut HashSet<String>,
    sym: &mut Vec<String>,
    min_len: usize,
) -> String {
    loop {
        let len = min_len + rng.below(2); // min_len .. min_len+1
        let mut s = String::new();
        for _ in 0..len {
            s.push(SYM_ALPHABET[rng.below(SYM_ALPHABET.len())] as char);
        }
        if used.contains(&s) {
            continue;
        }
        // Reject if s is a prefix of, or has as a prefix, any existing symbol lexeme.
        if sym.iter().any(|e| e.starts_with(&s) || s.starts_with(e)) {
            continue;
        }
        used.insert(s.clone());
        sym.push(s.clone());
        return s;
    }
}

// ----------------------------------------------------------------------------
// Scanner patching helpers.
// ----------------------------------------------------------------------------

/// Rename an `<ST_IN_SCRIPTING>"orig" { ... }` rule's quoted lexeme to `scrambled`.
/// Matches the exact quoted literal (including the trailing quote) so that, e.g.,
/// renaming "==" never touches the "===" rule. Returns true if a rule was found.
fn rename_scripting_rule(lines: &mut [String], orig: &str, scrambled: &str) -> bool {
    let needle = format!("<ST_IN_SCRIPTING>\"{}\"", orig);
    let quoted_orig = format!("\"{}\"", orig);
    let quoted_new = format!("\"{}\"", scrambled);
    for line in lines.iter_mut() {
        let trimmed = line.trim_start();
        if let Some(rest) = trimmed.strip_prefix(&needle) {
            // Ensure the quoted literal is complete and this is a *plain* rule:
            // the next char must begin the action block (space/tab before `{`) or
            // an alternation (`|`). We deliberately reject `{` here so a composite
            // rule like `"yield"{WHITESPACE}"from"` or `"enum"{WHITESPACE}...`
            // (where `{` opens a named-definition reference, not the action) is
            // NOT mistaken for the plain `"yield"`/`"enum"` keyword rule.
            let ok = rest
                .chars()
                .next()
                .map(|c| c == ' ' || c == '\t' || c == '|')
                .unwrap_or(false);
            if ok {
                // Replace only the first occurrence of the quoted original.
                if let Some(pos) = line.find(&quoted_orig) {
                    line.replace_range(pos..pos + quoted_orig.len(), &quoted_new);
                    return true;
                }
            }
        }
    }
    false
}

/// For a rule that lists two alternatives, e.g. `<ST_IN_SCRIPTING>"!="|"<>"`,
/// rename both quoted alternatives on that line.
fn rename_scripting_rule_alt(
    lines: &mut [String],
    orig_a: &str,
    orig_b: &str,
    new_a: &str,
    new_b: &str,
) -> bool {
    let needle = format!("<ST_IN_SCRIPTING>\"{}\"|\"{}\"", orig_a, orig_b);
    for line in lines.iter_mut() {
        if line.trim_start().starts_with(&needle) {
            *line = line
                .replacen(&format!("\"{}\"", orig_a), &format!("\"{}\"", new_a), 1)
                .replacen(&format!("\"{}\"", orig_b), &format!("\"{}\"", new_b), 1);
            return true;
        }
    }
    false
}

/// Replace every occurrence of a literal `from` with `to` across all lines.
/// Returns the number of lines changed. Used for state-prefixed rule patterns
/// that appear on more than one rule line (e.g. the two <?php variants).
fn replace_literal_all(lines: &mut [String], from: &str, to: &str) -> usize {
    let mut n = 0;
    for line in lines.iter_mut() {
        if line.contains(from) {
            *line = line.replace(from, to);
            n += 1;
        }
    }
    n
}

/// On the rule line that (trimmed) starts with `line_prefix`, replace the first
/// occurrence of `from` with `to`. Used to peel one alternative off a shared
/// rule, e.g. turn `"["|"("` into `"["`.
fn replace_on_rule_line(lines: &mut [String], line_prefix: &str, from: &str, to: &str) -> bool {
    for line in lines.iter_mut() {
        if line.trim_start().starts_with(line_prefix) {
            if let Some(pos) = line.find(from) {
                line.replace_range(pos..pos + from.len(), to);
                return true;
            }
        }
    }
    false
}

/// Insert a block of lines immediately before the `<ST_IN_SCRIPTING>{TOKENS}`
/// catch-all rule, so explicit single-char rules take precedence over it.
fn insert_before_catchall(lines: &mut Vec<String>, block: Vec<String>) {
    for (i, line) in lines.iter().enumerate() {
        if line.trim_start().starts_with("<ST_IN_SCRIPTING>{TOKENS}") {
            let mut tail = lines.split_off(i);
            lines.extend(block);
            lines.append(&mut tail);
            return;
        }
    }
    eprintln!("  [symbols] WARNING: {{TOKENS}} catch-all not found; rules not inserted");
}

/// Rewrite the `TOKENS [...]` macro, dropping the scrambled single chars. The
/// class is re-emitted in a canonical form that avoids range metacharacters:
/// '-' is placed last and '^' is never first.
fn rebuild_tokens_class(lines: &mut [String], removed: &[char]) {
    // Full original single-char token set recognised via {TOKENS}.
    let original = [';', ':', ',', '.', '|', '^', '&', '+', '-', '/', '*', '=',
                    '%', '!', '~', '$', '<', '>', '?', '@'];
    let mut remaining: Vec<char> =
        original.iter().copied().filter(|c| !removed.contains(c)).collect();
    // Canonicalise: '^' not first, '-' last.
    remaining.sort_by_key(|&c| (c == '-', c == '^', c as u32));
    let class: String = remaining.into_iter().collect();
    for line in lines.iter_mut() {
        if line.trim_start().starts_with("TOKENS ") && line.contains('[') {
            *line = format!("TOKENS [{}]", class);
            return;
        }
    }
    eprintln!("  [symbols] WARNING: TOKENS macro not found; class not rebuilt");
}

// ----------------------------------------------------------------------------
// Factor tables.
// ----------------------------------------------------------------------------

// Keywords aligned with the transformer's KEYWORD_TOKEN_TYPES. Each is a plain
// `<ST_IN_SCRIPTING>"kw"` rule in 8.x. Intentionally excluded:
//   __halt_compiler (consumes rest of file), yield-from (compound rule),
//   enum (contextual compound rules) -- these need bespoke handling.
const KEYWORDS: &[&str] = &[
    "exit", "die", "fn", "function", "const", "return", "yield", "try", "catch",
    "finally", "throw", "if", "elseif", "endif", "else", "while", "endwhile",
    "do", "for", "endfor", "foreach", "endforeach", "declare", "enddeclare",
    "instanceof", "as", "switch", "match", "endswitch", "case", "default",
    "break", "continue", "goto", "echo", "print", "class", "interface", "trait",
    "extends", "implements", "new", "clone", "var", "namespace", "use",
    "insteadof", "require", "require_once", "include", "include_once", "eval",
    "isset", "empty", "unset", "list", "global", "static", "abstract", "final",
    "private", "protected", "public", "readonly", "and", "or", "xor", "array",
    "callable",
];

// Multi-char operators with dedicated single-lexeme rules. Order longest-first
// is irrelevant to correctness (we match exact quoted literals) but kept tidy.
const OPERATORS: &[&str] = &[
    "?->", "->", "::", "...", "??=", "??", "===", "!==", "==", "<=>", "<<=",
    ">>=", "**=", "<=", ">=", "+=", "-=", "*=", "/=", ".=", "%=", "&=", "|=",
    "^=", "=>", "++", "--", "**", "||", "&&", "<<", ">>",
];
// `!=` and `<>` share one rule (T_IS_NOT_EQUAL).

// ----------------------------------------------------------------------------
// Main.
// ----------------------------------------------------------------------------

struct Args {
    php_src: PathBuf,
    factors: Vec<String>,
    seed: Option<String>,
    out: PathBuf,
}

fn parse_args() -> Args {
    let mut php_src = PathBuf::from("/usr/src/php");
    let mut factors = vec!["keywords".to_string()];
    let mut seed = None;
    let mut out = PathBuf::from("/var/lib/encrypted-execution/token-map.json");
    let argv: Vec<String> = std::env::args().collect();
    let mut i = 1;
    while i < argv.len() {
        match argv[i].as_str() {
            "--php-src" => { i += 1; php_src = PathBuf::from(&argv[i]); }
            "--factors" => {
                i += 1;
                factors = argv[i].split(',').map(|s| s.trim().to_string())
                    .filter(|s| !s.is_empty()).collect();
            }
            "--seed" => { i += 1; seed = Some(argv[i].clone()); }
            "--out" => { i += 1; out = PathBuf::from(&argv[i]); }
            other => {
                eprintln!("php-scrambler: unknown argument '{}'", other);
                exit(2);
            }
        }
        i += 1;
    }
    Args { php_src, factors, seed, out }
}

fn want(factors: &[String], name: &str) -> bool {
    factors.iter().any(|f| f == name || f == "all")
}

fn main() {
    let args = parse_args();
    let mut rng = match &args.seed {
        Some(s) => Rng::from_seed(s),
        None => Rng::from_entropy(),
    };

    let scanner_path = args.php_src.join("Zend/zend_language_scanner.l");
    let content = match fs::read_to_string(&scanner_path) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("php-scrambler: cannot read {}: {}", scanner_path.display(), e);
            exit(1);
        }
    };
    let mut lines: Vec<String> = content.split('\n').map(|s| s.to_string()).collect();

    let mut map: BTreeMap<String, String> = BTreeMap::new();
    let mut counts: BTreeMap<&str, (usize, usize)> = BTreeMap::new(); // factor -> (done, skipped)

    // Seed `used` with every original lexeme (both cases for keywords, all
    // operators and single-char punctuation) so a generated scrambled lexeme can
    // never alias an original one -- avoids confusing swaps like && -> -- and any
    // longest-match ambiguity against lexemes we keep.
    let mut used: HashSet<String> = HashSet::new();
    let mut sym: Vec<String> = Vec::new(); // prefix-free registry of symbol lexemes
    for &kw in KEYWORDS {
        used.insert(kw.to_string());
        used.insert(kw.to_uppercase());
    }
    for &op in OPERATORS {
        used.insert(op.to_string());
    }
    for p in ["!=", "<>", ";", ",", ":", ".", "|", "^", "&", "+", "-", "*", "/",
              "=", "%", "!", "~", "$", "<", ">", "?", "@", "(", ")", "[", "]",
              "{", "}"] {
        used.insert(p.to_string());
    }

    if want(&args.factors, "keywords") {
        let mut done = 0;
        let mut skipped = 0;
        for &kw in KEYWORDS {
            let s = gen_keyword_lexeme(&mut rng, &mut used);
            // Grammar may spell a keyword rule in upper case (re2c --case-inverted
            // makes double-quoted literals case-insensitive, e.g. "AND"/"OR"/"XOR").
            let found = rename_scripting_rule(&mut lines, kw, &s)
                || rename_scripting_rule(&mut lines, &kw.to_uppercase(), &s);
            if found {
                map.insert(kw.to_string(), s);
                done += 1;
            } else {
                used.remove(&s);
                eprintln!("  [keywords] rule not found, skipping: {}", kw);
                skipped += 1;
            }
        }
        counts.insert("keywords", (done, skipped));
    }

    if want(&args.factors, "operators") {
        let mut done = 0;
        let mut skipped = 0;
        for &op in OPERATORS {
            let s = gen_symbol_lexeme(&mut rng, &mut used, &mut sym, 2);
            if rename_scripting_rule(&mut lines, op, &s) {
                map.insert(op.to_string(), s);
                done += 1;
            } else {
                used.remove(&s);
                eprintln!("  [operators] rule not found, skipping: {}", op);
                skipped += 1;
            }
        }
        // !=  and  <>  (shared rule)
        let sa = gen_symbol_lexeme(&mut rng, &mut used, &mut sym, 2);
        let sb = gen_symbol_lexeme(&mut rng, &mut used, &mut sym, 2);
        if rename_scripting_rule_alt(&mut lines, "!=", "<>", &sa, &sb) {
            map.insert("!=".to_string(), sa);
            map.insert("<>".to_string(), sb);
            done += 1;
        } else {
            used.remove(&sa);
            used.remove(&sb);
            eprintln!("  [operators] rule not found, skipping: != / <>");
            skipped += 1;
        }
        counts.insert("operators", (done, skipped));
    }

    if want(&args.factors, "symbols") {
        let mut done = 0usize;
        let skipped = 0usize;

        // (a) Curly braces: rename the ST_IN_SCRIPTING code-block rules. Their
        // actions reference the literal '{' / '}', so renaming the pattern is
        // enough. Interpolation openers ({$, ${) are distinct string-lexer-state
        // rules and are intentionally left alone.
        let lbrace = gen_symbol_lexeme(&mut rng, &mut used, &mut sym, 2);
        if rename_scripting_rule(&mut lines, "{", &lbrace) {
            map.insert("{".into(), lbrace); done += 1;
        } else { eprintln!("  [symbols] '{{' rule not found"); }
        let rbrace = gen_symbol_lexeme(&mut rng, &mut used, &mut sym, 2);
        if rename_scripting_rule(&mut lines, "}", &rbrace) {
            map.insert("}".into(), rbrace); done += 1;
        } else { eprintln!("  [symbols] '}}' rule not found"); }

        // (b) Parentheses: split out of the shared "["|"(" / "]"|")" rules so we
        // scramble parens while leaving brackets literal (brackets carry the
        // var-offset-in-string complication, deferred to a later milestone).
        let lparen = gen_symbol_lexeme(&mut rng, &mut used, &mut sym, 2);
        let rparen = gen_symbol_lexeme(&mut rng, &mut used, &mut sym, 2);
        let split_open = replace_on_rule_line(&mut lines, "<ST_IN_SCRIPTING>\"[\"|\"(\"", "\"[\"|\"(\"", "\"[\"");
        let split_close = replace_on_rule_line(&mut lines, "<ST_IN_SCRIPTING>\"]\"|\")\"", "\"]\"|\")\"", "\"]\"");
        if split_open && split_close {
            insert_before_catchall(&mut lines, vec![
                format!("<ST_IN_SCRIPTING>\"{}\" {{", lparen),
                "\tenter_nesting('(');".into(),
                "\tRETURN_TOKEN('(');".into(),
                "}".into(),
                format!("<ST_IN_SCRIPTING>\"{}\" {{", rparen),
                "\tRETURN_EXIT_NESTING_TOKEN(')');".into(),
                "}".into(),
            ]);
            map.insert("(".into(), lparen); done += 1;
            map.insert(")".into(), rparen); done += 1;
        } else {
            used.remove(&lparen); used.remove(&rparen);
            eprintln!("  [symbols] paren rules not found; skipping ( )");
        }

        // (c) Single-char tokens handled by the {TOKENS} catch-all. Their
        // multi-char operator forms were already renamed (factor B), so each is
        // now unambiguous. Give each an explicit rule above the catch-all and
        // drop it from the TOKENS character class.
        let singles = [';', ',', '@', '~', '!', '%', '|', '^', '=', '+', '-', '*'];
        let mut rules = Vec::new();
        let mut scrambled_singles: Vec<char> = Vec::new();
        for &ch in &singles {
            let s = gen_symbol_lexeme(&mut rng, &mut used, &mut sym, 2);
            rules.push(format!("<ST_IN_SCRIPTING>\"{}\" {{", s));
            rules.push(format!("\tRETURN_TOKEN('{}');", ch));
            rules.push("}".into());
            map.insert(ch.to_string(), s);
            scrambled_singles.push(ch);
            done += 1;
        }
        insert_before_catchall(&mut lines, rules);
        rebuild_tokens_class(&mut lines, &scrambled_singles);

        counts.insert("symbols", (done, skipped));
    }
    if want(&args.factors, "syntax") {
        let mut done = 0usize;
        // NOTE on the open tag: `<?php` is NOT scrambled here. It is recognised
        // not only by a grammar rule but also by a hard-coded C check in the
        // INITIAL-state inline-HTML fast path (strncasecmp(YYCURSOR+1,"php",3)),
        // which decides where to stop emitting inline HTML. Renaming the grammar
        // rule alone leaves that C check looking for literal "<?php", so the
        // marker would be swallowed as HTML. Scrambling the open tag therefore
        // needs a C-level patch of the inline-HTML action, not a lexeme rename;
        // it is also low value (injection happens past the open tag). See
        // docs/symbol-scrambling.md.
        //
        // The close tag `?>` IS pure ST_IN_SCRIPTING grammar and renames cleanly.
        let close_lex = gen_symbol_lexeme(&mut rng, &mut used, &mut sym, 2);
        let n_close = replace_literal_all(&mut lines, "<ST_IN_SCRIPTING>\"?>\"",
            &format!("<ST_IN_SCRIPTING>\"{}\"", close_lex));
        if n_close > 0 {
            map.insert("?>".into(), close_lex);
            done += 1;
        } else {
            used.remove(&close_lex);
            eprintln!("  [syntax] ?> rule not found");
        }
        counts.insert("syntax", (done, 0));
    }

    // Write patched scanner.
    let new_content = lines.join("\n");
    if let Err(e) = fs::write(&scanner_path, new_content) {
        eprintln!("php-scrambler: cannot write {}: {}", scanner_path.display(), e);
        exit(1);
    }

    // Write token map as JSON.
    if let Some(parent) = args.out.parent() {
        let _ = fs::create_dir_all(parent);
    }
    let mut json = String::from("{\n");
    let n = map.len();
    for (i, (k, v)) in map.iter().enumerate() {
        json.push_str("  ");
        json.push_str(&json_string(k));
        json.push_str(": ");
        json.push_str(&json_string(v));
        if i + 1 < n {
            json.push(',');
        }
        json.push('\n');
    }
    json.push_str("}\n");
    if let Err(e) = fs::write(&args.out, json) {
        eprintln!("php-scrambler: cannot write {}: {}", args.out.display(), e);
        exit(1);
    }

    eprintln!("php-scrambler: wrote {} mappings to {}", n, args.out.display());
    for (factor, (done, skipped)) in &counts {
        eprintln!("  {}: {} scrambled, {} skipped", factor, done, skipped);
    }
}

fn json_string(s: &str) -> String {
    let mut out = String::from("\"");
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\t' => out.push_str("\\t"),
            '\r' => out.push_str("\\r"),
            _ => out.push(c),
        }
    }
    out.push('"');
    out
}

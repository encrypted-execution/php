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
use std::sync::atomic::{AtomicUsize, Ordering};

mod grammar;

// Every patch site that is not found is a WARNING. With --strict (used by the
// image builds) any warning fails the run, so a PHP version whose scanner or
// engine source moved can never silently produce a partially scrambled
// interpreter.
static WARNINGS: AtomicUsize = AtomicUsize::new(0);
macro_rules! warn {
    ($($arg:tt)*) => {{
        WARNINGS.fetch_add(1, Ordering::SeqCst);
        eprintln!($($arg)*);
    }};
}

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
        // Read exactly 32 bytes: /dev/urandom is endless, so fs::read() on it
        // never returns (it grows the buffer until the process is OOM-killed).
        // No entropy means no dialect: refuse rather than fall back to a
        // constant seed.
        use std::io::Read;
        let mut b = [0u8; 32];
        if let Err(e) = fs::File::open("/dev/urandom").and_then(|mut f| f.read_exact(&mut b)) {
            eprintln!("php-scrambler: cannot read /dev/urandom ({}); pass --seed", e);
            exit(1);
        }
        let mut s: u64 = 0x243f6a8885a308d3;
        for (i, x) in b.iter().enumerate() {
            s ^= (*x as u64) << ((i % 8) * 8);
            s = s.wrapping_mul(0x100000001b3).wrapping_add(i as u64);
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

/// True if a plain `<ST_IN_SCRIPTING>"orig"` rule exists (no modification).
fn has_scripting_rule(lines: &[String], orig: &str) -> bool {
    let mut probe = lines.to_vec();
    rename_scripting_rule(&mut probe, orig, "x")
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
    warn!("  [symbols] WARNING: {{TOKENS}} catch-all not found; rules not inserted");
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
    // Define SCRAMBLED_TOKENS next to TOKENS and point only the ST_IN_SCRIPTING
    // catch-all at it. {TOKENS} itself stays vanilla because ST_VAR_OFFSET
    // ("$a[-1]", lexed by the string sub-lexer with a literal `-`) uses it too.
    let mut defined = false;
    for i in 0..lines.len() {
        if lines[i].trim_start().starts_with("TOKENS ") && lines[i].contains('[') {
            let def = format!("{}\nSCRAMBLED_TOKENS [{}]", lines[i], class);
            lines[i] = def;
            defined = true;
            break;
        }
    }
    let catchall = replace_on_rule_line(lines, "<ST_IN_SCRIPTING>{TOKENS}", "{TOKENS}", "{SCRAMBLED_TOKENS}");
    if !defined || !catchall {
        warn!("  [symbols] WARNING: TOKENS macro/catch-all not found; class not rebuilt");
    }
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
    strict: bool,
    open_tag: OpenTag,
    /// Opt-in grammar scrambling (`--grammar`, default off).
    grammar: bool,
    /// Explicit grammar choice `if=KBC,while=...` (tests), or the n-th point
    /// of the choice space; default: drawn from the seed.
    grammar_choice: Option<String>,
    grammar_index: Option<u128>,
    /// Separate seed for the grammar draws (default: continue the lexical
    /// RNG stream), so tests can vary the grammar under the same lexemes.
    grammar_seed: Option<String>,
    /// Patch only Zend/zend_language_parser.y (conflict enumeration).
    grammar_only: bool,
}

/// Opt-in open-tag scrambling (`--open-tag`, default off). See
/// `patch_open_tag()` for what each mode does to the vanilla tags.
#[derive(Clone, Copy, PartialEq)]
enum OpenTag {
    Off,
    /// The dialect's own tags are secret; a vanilla `<?php` / `<?=` (and `<?`
    /// with short_open_tag) is a ParseError with a distinctive message.
    Trap,
    /// The dialect's own tags are secret; a vanilla tag is plain inline HTML
    /// (the file is echoed, nothing runs) and the attempt is logged.
    Inert,
}

fn parse_args() -> Args {
    let mut php_src = PathBuf::from("/usr/src/php");
    let mut factors = vec!["keywords".to_string()];
    let mut seed = None;
    let mut out = PathBuf::from("/var/lib/encrypted-execution/token-map.json");
    let mut strict = false;
    let mut open_tag = OpenTag::Off;
    let mut grammar = false;
    let mut grammar_choice = None;
    let mut grammar_index = None;
    let mut grammar_seed = None;
    let mut grammar_only = false;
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
            "--strict" => { strict = true; }
            "--open-tag" => {
                i += 1;
                open_tag = match argv.get(i).map(|s| s.as_str()) {
                    Some("off") => OpenTag::Off,
                    Some("trap") => OpenTag::Trap,
                    Some("inert") => OpenTag::Inert,
                    other => {
                        eprintln!("php-scrambler: --open-tag must be off, trap or inert, not {:?}", other);
                        exit(2);
                    }
                };
            }
            "--grammar" => { grammar = true; }
            "--grammar-choice" => { i += 1; grammar = true; grammar_choice = Some(argv[i].clone()); }
            "--grammar-index" => {
                i += 1; grammar = true;
                grammar_index = Some(argv[i].parse().unwrap_or_else(|_| {
                    eprintln!("php-scrambler: --grammar-index wants a number"); exit(2) }));
            }
            "--grammar-seed" => { i += 1; grammar = true; grammar_seed = Some(argv[i].clone()); }
            "--grammar-only" => { grammar = true; grammar_only = true; }
            "--grammar-space" => {
                // the whole choice space, one construct per line
                println!("{} dialect grammars ({:.2} bits)", grammar::space_size(),
                    (grammar::space_size() as f64).log2());
                for c in grammar::CONSTRUCTS {
                    println!("{} vanilla={} variants={}", c.name, c.vanilla, c.variants.join(","));
                }
                exit(0);
            }
            other => {
                eprintln!("php-scrambler: unknown argument '{}'", other);
                exit(2);
            }
        }
        i += 1;
    }
    // The seed may also come from the environment, which (unlike argv, see
    // /proc/<pid>/cmdline) is not readable by other users.
    if seed.is_none() {
        seed = std::env::var("SCRAMBLE_SEED").ok().filter(|s| !s.is_empty());
    }
    if grammar && grammar_seed.is_none() {
        grammar_seed = std::env::var("SCRAMBLE_GRAMMAR_SEED").ok().filter(|s| !s.is_empty());
    }
    // tests (engine/tests/grammar-errors-test.sh): one specific grammar
    if grammar && grammar_index.is_none() && grammar_choice.is_none() {
        if let Some(v) = std::env::var("SCRAMBLE_GRAMMAR_INDEX").ok().filter(|s| !s.is_empty()) {
            grammar_index = Some(v.parse().unwrap_or_else(|_| {
                eprintln!("php-scrambler: SCRAMBLE_GRAMMAR_INDEX wants a number"); exit(2) }));
        }
    }
    Args { php_src, factors, seed, out, strict, open_tag, grammar, grammar_choice, grammar_index,
           grammar_seed, grammar_only }
}

/// The dialect's grammar: an explicit choice or index (tests), else one draw
/// per construct (from --grammar-seed if given, else the main RNG stream).
fn pick_grammar(args: &Args, rng: &mut Rng) -> BTreeMap<String, String> {
    if let Some(c) = &args.grammar_choice {
        return grammar::parse_choice(c).unwrap_or_else(|e| { eprintln!("php-scrambler: {}", e); exit(2) });
    }
    if let Some(i) = args.grammar_index {
        if i >= grammar::space_size() {
            eprintln!("php-scrambler: --grammar-index {} >= {}", i, grammar::space_size());
            exit(2);
        }
        return grammar::choice_at(i);
    }
    let mut own = args.grammar_seed.as_ref().map(|s| Rng::from_seed(&format!("grammar:{}", s)));
    let r = own.as_mut().unwrap_or(rng);
    let mut m = BTreeMap::new();
    for c in grammar::CONSTRUCTS {
        m.insert(c.name.to_string(), c.variants[r.below(c.variants.len())].to_string());
    }
    m
}

/// Rewrite Zend/zend_language_parser.y for the grammar choice (fatal on any
/// rule that is not found exactly once: never a partially scrambled grammar).
fn patch_parser_file(args: &Args, choice: &BTreeMap<String, String>) {
    let path = args.php_src.join("Zend/zend_language_parser.y");
    let y = fs::read_to_string(&path).unwrap_or_else(|e| {
        eprintln!("php-scrambler: cannot read {}: {}", path.display(), e); exit(1) });
    let mut out = grammar::patch_grammar(&y, choice).unwrap_or_else(|e| {
        eprintln!("php-scrambler: {}", e); exit(3) });
    // syntax errors must not spell out the grammar (bison's expected-token
    // list) or translate the dialect (vanilla token names). The control
    // build of engine/tests/grammar-errors-test.sh keeps vanilla messages.
    if std::env::var("EE_GRAMMAR_KEEP_EXPECTED").map(|v| v == "1").unwrap_or(false) {
        eprintln!("  [grammar] EE_GRAMMAR_KEEP_EXPECTED=1: vanilla syntax-error messages (test control only)");
    } else {
        out = grammar::hide_error_details(&out).unwrap_or_else(|e| {
            eprintln!("php-scrambler: {}", e); exit(3) });
    }
    fs::write(&path, out).unwrap_or_else(|e| {
        eprintln!("php-scrambler: cannot write {}: {}", path.display(), e); exit(1) });
    // the choice is part of the dialect secret: never in a dialect build's
    // log (the entrypoint forwards the build output to the container log),
    // only for --grammar-only experiments
    if args.grammar_only {
        let desc: Vec<String> = choice.iter().map(|(k, v)| format!("{}={}", k, v)).collect();
        eprintln!("  [grammar] {}", desc.join(" "));
    }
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

    if args.grammar_only {
        // conflict enumeration: patch only the grammar, for the given choice
        let choice = pick_grammar(&args, &mut rng);
        patch_parser_file(&args, &choice);
        exit(0);
    }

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
    // `:` stays a literal single-char token (ternary, labels, alternative syntax,
    // named args, return types) yet is in SYM_ALPHABET. It can sit directly
    // before a scrambled lexeme in whitespace-free source (`$a?1:-1`), so it is
    // seeded into the prefix-free registry: no scrambled lexeme may start with
    // `:`, otherwise `:` + the next lexeme could re-lex as a different, longer
    // scrambled lexeme (e.g. `:` `,,` -> `:,` `,`).
    sym.push(":".to_string());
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
                warn!("  [keywords] rule not found, skipping: {}", kw);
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
                warn!("  [operators] rule not found, skipping: {}", op);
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
            warn!("  [operators] rule not found, skipping: != / <>");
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
        } else { warn!("  [symbols] '{{' rule not found"); }
        let rbrace = gen_symbol_lexeme(&mut rng, &mut used, &mut sym, 2);
        if rename_scripting_rule(&mut lines, "}", &rbrace) {
            map.insert("}".into(), rbrace); done += 1;
        } else { warn!("  [symbols] '}}' rule not found"); }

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
            warn!("  [symbols] paren rules not found; skipping ( )");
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
        // NOTE on the open tag: `<?php` is NOT scrambled here (see the opt-in
        // --open-tag, patch_open_tag(), which does the C patch). It is recognised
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
            // The close-tag action decides whether the optional trailing
            // newline was consumed by testing for the literal last char `>`.
            // A scrambled lexeme never ends in `>`, so unpatched every close
            // tag would bump the line counter (all later __LINE__ / error
            // lines drift). Test for the newline itself instead.
            let n_fix = replace_literal_all(&mut lines, "if (yytext[yyleng-1] != '>') {",
                "if (yytext[yyleng-1] == '\\n' || yytext[yyleng-1] == '\\r') {");
            if n_fix != 1 {
                warn!("  [syntax] WARNING: close-tag newline check not patched ({} sites)", n_fix);
            }
            map.insert("?>".into(), close_lex);
            done += 1;
        } else {
            used.remove(&close_lex);
            warn!("  [syntax] ?> rule not found");
        }
        counts.insert("syntax", (done, 0));
    }

    // PHP 8.4+ tokens: asymmetric-visibility modifiers (`public(set)`, ...)
    // and the 8.5 pipe operator `|>`. Handled after every other factor, and a
    // lexeme is drawn only when the rule exists, so a dialect generated for an
    // older PHP (which has no such rules) is bit-identical, for the same seed,
    // to what earlier versions of this tool produced.
    if want(&args.factors, "keywords") {
        let (mut done, skipped) = counts.get("keywords").copied().unwrap_or((0, 0));
        for kw in ["public(set)", "protected(set)", "private(set)"] {
            if has_scripting_rule(&lines, kw) {
                let s = gen_keyword_lexeme(&mut rng, &mut used);
                rename_scripting_rule(&mut lines, kw, &s);
                map.insert(kw.to_string(), s);
                done += 1;
            }
        }
        counts.insert("keywords", (done, skipped));
    }
    if want(&args.factors, "operators") {
        let (mut done, skipped) = counts.get("operators").copied().unwrap_or((0, 0));
        for op in ["|>"] {
            if has_scripting_rule(&lines, op) {
                let s = gen_symbol_lexeme(&mut rng, &mut used, &mut sym, 2);
                rename_scripting_rule(&mut lines, op, &s);
                map.insert(op.to_string(), s);
                done += 1;
            }
        }
        counts.insert("operators", (done, skipped));
    }

    // Open tags (opt-in, --open-tag; off by default). Drawn LAST, and only when
    // enabled, so with the option off every other lexeme of a seed is
    // bit-identical to what earlier versions of this tool produced.
    if args.open_tag != OpenTag::Off {
        let open = gen_open_tag(&mut rng, &mut used, None);
        let echo = gen_open_tag(&mut rng, &mut used, Some(&open));
        if patch_open_tag(&mut lines, &open, &echo, args.open_tag) {
            map.insert("<?php".into(), open);
            map.insert("<?=".into(), echo);
            counts.insert("open-tag", (2, 0));
        } else {
            counts.insert("open-tag", (0, 2));
        }
    }

    patch_lookahead_rules(&mut lines, &map);
    patch_internal_default_values(&args.php_src, &map);

    // Grammar scrambling (opt-in, --grammar; off by default). Drawn after
    // every lexeme, and only when enabled, so with the option off a seed gives
    // exactly the dialect it gave before. The choices go into the token map as
    // "@grammar.<construct>" entries (not lexemes: never translated by the
    // zend_API.c default-value translator, which ran above).
    let mut grammar_entries: Vec<(String, String)> = Vec::new();
    if args.grammar {
        let choice = pick_grammar(&args, &mut rng);
        patch_parser_file(&args, &choice);
        for (k, v) in &choice {
            grammar_entries.push((format!("@grammar.{}", k), v.clone()));
        }
        counts.insert("grammar", (choice.len(), 0));
    }
    // The line directive `/*@line N*/`: the grammar rewrite emits it before a
    // moved component; with a secret open tag the transformer emits it after
    // `<?tag` + a newline it inserts before a comment on the tag's line (so a
    // `Plugin Name:` header stays first on its line). Neither option on: the
    // scanner is untouched.
    if args.grammar || args.open_tag != OpenTag::Off {
        let anchor = "<ST_IN_SCRIPTING,ST_LOOKING_FOR_PROPERTY>\"/*\"|\"/**\"{WHITESPACE} {";
        match lines.iter().position(|l| l.trim_end() == anchor) {
            Some(i) => { lines.splice(i..i, grammar::scanner_line_directive_rule()); }
            None => {
                // without the directive the transformer cannot keep line numbers
                eprintln!("php-scrambler: comment rule not found: cannot add the line directive");
                exit(3);
            }
        }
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
    let mut all: Vec<(&String, &String)> = map.iter().collect();
    all.extend(grammar_entries.iter().map(|(k, v)| (k, v)));
    let n = all.len();
    for (i, (k, v)) in all.into_iter().enumerate() {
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
    let w = WARNINGS.load(Ordering::SeqCst);
    if args.strict && w > 0 {
        eprintln!("php-scrambler: --strict: {} warning(s) above; refusing to produce a partial dialect", w);
        exit(3);
    }
}

/// Rules OUTSIDE plain `<ST_IN_SCRIPTING>"lexeme"` form that embed a renamed
/// lexeme as LOOKAHEAD context (or share a character class with the renamed
/// single chars). Renaming only the main rule leaves these looking for the
/// vanilla spelling, which transformed code no longer contains:
///
///  * `enum` disambiguation: `"enum"{WS}("extends"|"implements")` keeps a class
///    NAMED `enum` (e.g. `class A extends Enum implements I`) an identifier.
///    With the keywords renamed the lookahead must name the scrambled lexemes,
///    or the `"enum"{WS}[a-zA-Z_]` rule wins and yields T_ENUM -> parse error.
///  * by-ref variadic params: `"&"{WS}("$"|"...")` must also see the scrambled
///    `...`, or `function f(&...$a)` lexes `&` as the "not followed by var"
///    token -> parse error.
///  * `"${name}"`: `<ST_LOOKING_FOR_VARNAME>{LABEL}[[}]` must also accept the
///    scrambled `}`; otherwise `name` is lexed as a constant, not a var name.
///  * `"$a[-1]"`: the string var-offset state reuses `{TOKENS}` for its `-`.
///    The ST_IN_SCRIPTING catch-all gets its own reduced class (the scrambled
///    singles removed) instead, so `{TOKENS}` stays vanilla for ST_VAR_OFFSET.
fn patch_lookahead_rules(lines: &mut [String], map: &BTreeMap<String, String>) {
    if let (Some(ext), Some(imp)) = (map.get("extends"), map.get("implements")) {
        let ok = replace_on_rule_line(
            lines,
            "<ST_IN_SCRIPTING>\"enum\"{WHITESPACE_OR_COMMENTS}(\"extends\"|\"implements\")",
            "(\"extends\"|\"implements\")",
            &format!("(\"{}\"|\"{}\")", ext, imp),
        );
        if !ok { warn!("  [keywords] WARNING: enum extends/implements lookahead not found"); }
    }
    if let Some(ell) = map.get("...") {
        let ok = replace_on_rule_line(
            lines,
            "<ST_IN_SCRIPTING>\"&\"{OPTIONAL_WHITESPACE_OR_COMMENTS}(\"$\"|\"...\")",
            "(\"$\"|\"...\")",
            &format!("(\"$\"|\"{}\")", ell),
        );
        if !ok { warn!("  [operators] WARNING: & followed-by-vararg lookahead not found"); }
    }
    if let Some(rb) = map.get("}") {
        let mut ok = false;
        let prefix = "<ST_LOOKING_FOR_VARNAME>{LABEL}[[}]";
        for idx in 0..lines.len() {
            if lines[idx].trim_start().starts_with(prefix) {
                lines[idx] = lines[idx].replacen("{LABEL}[[}]",
                    &format!("{{LABEL}}(\"[\"|\"}}\"|\"{}\")", rb), 1);
                // Action: give back the lookahead (1 char, or the whole
                // scrambled `}` lexeme). Scrambled lexemes never contain `[`/`}`.
                for j in idx + 1..(idx + 4).min(lines.len()) {
                    if lines[j].contains("yyless(yyleng - 1);") {
                        lines[j] = lines[j].replacen("yyless(yyleng - 1);",
                            &format!("yyless(yyleng - ((yytext[yyleng - 1] == '[' || yytext[yyleng - 1] == '}}') ? 1 : {}));", rb.len()), 1);
                        ok = true;
                        break;
                    }
                }
                break;
            }
        }
        if !ok { warn!("  [symbols] WARNING: ${{name}} varname lookahead not patched"); }
    }
}

/// A secret open tag: `<?` + a keyword-shaped lexeme (`[a-z][a-z0-9]{8,10}`
/// with at least one digit). It never starts with `php` / `xml` (no visual
/// or lexical confusion with `<?php` / `<?xml`), and the open and echo tags
/// are prefix-free against each other: in INITIAL state the tag is matched
/// without a mandatory following whitespace (a short `<?echo` becomes the tag
/// directly followed by a keyword), so one tag must never be the start of
/// the other.
fn gen_open_tag(rng: &mut Rng, used: &mut HashSet<String>, other: Option<&str>) -> String {
    loop {
        let s = gen_keyword_lexeme(rng, used);
        let tag = format!("<?{}", s);
        if s.starts_with("php") || s.starts_with("xml")
            || other.map(|o| o.starts_with(&tag) || tag.starts_with(o)).unwrap_or(false)
        {
            continue;
        }
        return tag;
    }
}

/// Scramble the INITIAL-state open tags (`<?php`, `<?=`, short `<?`).
///
/// Unlike every other lexeme, renaming the rules is not enough: the
/// inline-HTML fast path (`inline_char_handler`, in the `{ANY_CHAR}` rule)
/// scans for `<` and decides in C whether a tag starts there, with hard-coded
/// tests for `<?=`, `<?php[ \t\r\n]` and (short_open_tag) `<?`. So:
///
///  1. the four vanilla rules (`<?=`, `<?php` + whitespace, `<?php`, `<?`)
///     are replaced by
///       * `"<?ECHO"`              -> T_OPEN_TAG_WITH_ECHO (same action as `<?=`)
///       * `"<?OPEN"([ \t]|NL)?`   -> T_OPEN_TAG (consumes ONE following blank
///                                    or newline, exactly like `<?php`; the
///                                    blank is optional so a short `<?` tag
///                                    with no blank after it maps cleanly)
///       * the vanilla spellings, kept under the SAME conditions as vanilla
///         (so the vanilla meaning of a byte sequence never changes: what was
///         inline HTML stays inline HTML), with a new action:
///           trap:  PARSER mode -> ParseError "encrypted-execution: vanilla
///                  PHP open tag ..." (the script does not run)
///           inert: inline HTML (nothing runs, the source is echoed)
///         and, in both modes, PARSER mode writes one distinctive line to
///         the error log (always, whatever log_errors says);
///         token_get_all/highlight (not PARSER mode) see inline HTML
///  2. the fast-path condition also stops at the two secret tags.
///
/// Returns false (and warns) if the scanner does not have the expected shape.
fn patch_open_tag(lines: &mut Vec<String>, open: &str, echo: &str, mode: OpenTag) -> bool {
    let find = |lines: &Vec<String>, from: usize, pat: &str| {
        lines.iter().skip(from).position(|l| l.trim_end() == pat).map(|i| i + from)
    };
    let start = find(lines, 0, "<INITIAL>\"<?=\" {");
    let end = start.and_then(|s| find(lines, s, "<INITIAL>{ANY_CHAR} {"));
    let (start, end) = match (start, end) {
        (Some(s), Some(e)) => (s, e),
        _ => { warn!("  [open-tag] WARNING: INITIAL open-tag rules not found"); return false; }
    };
    // the region must hold exactly the four vanilla rules, nothing else
    let heads: Vec<&str> = lines[start..end].iter()
        .map(|l| l.trim_end()).filter(|l| l.starts_with('<')).collect();
    let want = ["<INITIAL>\"<?=\" {", "<INITIAL>\"<?php\"([ \\t]|{NEWLINE}) {",
                "<INITIAL>\"<?php\" {", "<INITIAL>\"<?\" {"];
    if heads != want {
        warn!("  [open-tag] WARNING: unexpected INITIAL open-tag rules {:?}", heads);
        return false;
    }

    // fast path: also stop in front of the secret tags (strncasecmp: re2c
    // runs with --case-inverted, so the rules' "..." literals, like the
    // vanilla `<?php`, are case-insensitive)
    let fast_old = "if (CG(short_tags) /* <? */";
    let rest = |t: &str| t[2..].to_string();
    let (o, e) = (rest(open), rest(echo));
    let fast_new = format!(
        "if (((size_t)(YYLIMIT - YYCURSOR) > {ol} && !strncasecmp((char*)YYCURSOR + 1, \"{o}\", {ol})) /* encrypted-execution: dialect open tag */\n\
         \t\t\t\t|| ((size_t)(YYLIMIT - YYCURSOR) > {el} && !strncasecmp((char*)YYCURSOR + 1, \"{e}\", {el})) /* dialect echo tag */\n\
         \t\t\t\t|| CG(short_tags) /* <? */",
        o = o, ol = o.len(), e = e, el = e.len());
    let fast = (end..lines.len()).find(|&i| lines[i].trim() == fast_old);
    match fast {
        Some(i) if lines[i - 1].trim() == "if (*YYCURSOR == '?') {" => {
            lines[i] = lines[i].replacen(fast_old, &fast_new, 1);
        }
        _ => { warn!("  [open-tag] WARNING: inline-HTML fast path not found"); return false; }
    }

    let vanilla = |tag: &str, cond: Option<&str>| -> Vec<String> {
        let mut v = Vec::new();
        let ind = if cond.is_some() { "\t\t" } else { "\t" };
        if let Some(c) = cond { v.push(format!("\tif ({}) {{", c)); }
        // PARSER mode only (compiling code; not token_get_all/highlight). The
        // line goes to the error log whatever log_errors/display_errors say
        // (so it survives a user turning log_errors off).
        let what = if mode == OpenTag::Trap { "rejected" } else { "served as inline HTML" };
        v.push(format!("{}if (PARSER_MODE()) {{", ind));
        v.push(format!("{}	extern void php_log_err_with_severity(const char *, int);", ind));
        v.push(format!("{}	char ee_msg[512];", ind));
        v.push(format!("{}	zend_string *ee_file = zend_get_compiled_filename();", ind));
        v.push(format!("{}	snprintf(ee_msg, sizeof(ee_msg), \"encrypted-execution: vanilla PHP open tag \\\"{}\\\" in %s on line %d {} (this code is not in the dialect of this interpreter)\", ee_file && ZSTR_LEN(ee_file) ? ZSTR_VAL(ee_file) : \"-\", (int) CG(zend_lineno));", ind, tag, what));
        v.push(format!("{}	php_log_err_with_severity(ee_msg, 4);", ind));
        if mode == OpenTag::Trap {
            v.push(format!("{}	zend_throw_exception(zend_ce_parse_error, \"encrypted-execution: vanilla PHP open tag \\\"{}\\\" (this code is not in the dialect of this interpreter)\", 0);", ind, tag));
            v.push(format!("{}	RETURN_TOKEN(T_ERROR);", ind));
        }
        v.push(format!("{}}}", ind));
        if cond.is_some() { v.push("\t}".into()); }
        v.push("\tgoto inline_char_handler;".into());
        v
    };
    let mut block: Vec<String> = Vec::new();
    block.push("/* encrypted-execution: the dialect's secret open tags (php-scrambler --open-tag) */".into());
    block.push(format!("<INITIAL>\"{}\" {{", echo));
    block.extend(["\tBEGIN(ST_IN_SCRIPTING);", "\tif (PARSER_MODE()) {",
        "\t\t/* We'll reject this as an identifier in zend_lex_tstring. */",
        "\t\tRETURN_TOKEN_WITH_IDENT(T_ECHO);", "\t}",
        "\tRETURN_TOKEN(T_OPEN_TAG_WITH_ECHO);", "}", ""].iter().map(|s| s.to_string()));
    block.push(format!("<INITIAL>\"{}\"([ \\t]|{{NEWLINE}})? {{", open));
    block.extend(["\tHANDLE_NEWLINE(yytext[yyleng-1]);", "\tBEGIN(ST_IN_SCRIPTING);",
        "\tRETURN_OR_SKIP_TOKEN(T_OPEN_TAG);", "}", ""].iter().map(|s| s.to_string()));
    block.push("/* the vanilla open tags: same match conditions as vanilla PHP, never code here */".into());
    block.push("<INITIAL>\"<?=\" {".into());
    block.extend(vanilla("<?=", None));
    block.push("}".into());
    block.push("".into());
    block.push("<INITIAL>\"<?php\"([ \\t]|{NEWLINE}) {".into());
    block.extend(vanilla("<?php", None));
    block.push("}".into());
    block.push("".into());
    block.push("<INITIAL>\"<?php\" {".into());
    block.push("\t/* vanilla: an open tag at end of file, or <? + phpX with short tags */".into());
    block.extend(vanilla("<?php", Some("YYCURSOR == YYLIMIT || CG(short_tags)")));
    block.push("}".into());
    block.push("".into());
    block.push("<INITIAL>\"<?\" {".into());
    block.extend(vanilla("<?", Some("CG(short_tags)")));
    block.push("}".into());
    block.push("".into());
    lines.splice(start..end, block);
    eprintln!("  [open-tag] open tags scrambled; vanilla open tags: {}",
        if mode == OpenTag::Trap { "trap (ParseError)" } else { "inert (inline HTML, logged)" });
    true
}

/// C string literal for `s` (ASCII lexemes only).
fn c_str(s: &str) -> String {
    let mut o = String::from("\"");
    for c in s.chars() {
        match c {
            '"' => o.push_str("\\\""),
            '\\' => o.push_str("\\\\"),
            '?' => o.push_str("\\?"), // no trigraphs
            _ => o.push(c),
        }
    }
    o.push('"');
    o
}

/// The engine itself compiles PHP source at runtime in one place: the default
/// value of an INTERNAL function parameter (arginfo stores it as a source
/// string such as "ENT_QUOTES | ENT_SUBSTITUTE | ENT_HTML401"). It is compiled
/// via get_default_via_ast() whenever a named-argument call skips that
/// parameter (`htmlspecialchars($s, double_encode: false)`) or Reflection asks
/// for it. That string is vanilla PHP (plus an appended vanilla `;`), so under
/// the scrambled lexer the call failed with a parse error "in  on line 1".
/// Patch Zend/zend_API.c so the default-value source is first rewritten into
/// the dialect by a small generated translator (string literals and numbers
/// copied verbatim, keywords and operators/symbols mapped, identifiers after
/// `::`/`->` left literal -- the same rules the PHP-side transformer applies).
fn patch_internal_default_values(php_src: &std::path::Path, map: &BTreeMap<String, String>) {
    let path = php_src.join("Zend/zend_API.c");
    let src = match fs::read_to_string(&path) {
        Ok(c) => c,
        Err(e) => { warn!("  [defaults] WARNING: cannot read {}: {}", path.display(), e); return; }
    };
    let mut syms: Vec<(&String, &String)> = map.iter()
        .filter(|(k, _)| k.as_str() != "?>" && !k.starts_with("<?")
            && !k.chars().next().map(|c| c.is_ascii_alphabetic()).unwrap_or(false))
        .collect();
    syms.sort_by(|a, b| b.0.len().cmp(&a.0.len())); // longest match first
    let kws: Vec<(&String, &String)> = map.iter()
        .filter(|(k, _)| k.chars().next().map(|c| c.is_ascii_alphabetic()).unwrap_or(false))
        .collect();
    let semi = map.get(";").cloned().unwrap_or_else(|| ";".to_string());

    let mut c = String::new();
    c.push_str("/* ---- encrypted-execution: generated by php-scrambler ---- */\n");
    c.push_str("#include <ctype.h>\n");
    c.push_str("#include \"zend_smart_str.h\"\n");
    c.push_str("static const char *const ee_sym_from[] = {");
    for (k, _) in &syms { c.push_str(&c_str(k)); c.push_str(", "); }
    c.push_str("NULL};\nstatic const char *const ee_sym_to[] = {");
    for (_, v) in &syms { c.push_str(&c_str(v)); c.push_str(", "); }
    c.push_str("NULL};\nstatic const char *const ee_kw_from[] = {");
    for (k, _) in &kws { c.push_str(&c_str(k)); c.push_str(", "); }
    c.push_str("NULL};\nstatic const char *const ee_kw_to[] = {");
    for (_, v) in &kws { c.push_str(&c_str(v)); c.push_str(", "); }
    c.push_str("NULL};\n");
    c.push_str(&format!("#define EE_SEMI {}\n", c_str(&semi)));
    c.push_str(r#"static zend_string *ee_translate_default(const char *s)
{
	smart_str out = {0};
	size_t n = strlen(s), i = 0;
	bool after_member = false;
	while (i < n) {
		unsigned char ch = (unsigned char) s[i];
		if (ch == '\'' || ch == '"') {
			size_t j = i + 1;
			while (j < n && (unsigned char) s[j] != ch) { j += (s[j] == '\\' && j + 1 < n) ? 2 : 1; }
			if (j < n) j++;
			smart_str_appendl(&out, s + i, j - i); i = j; after_member = false;
		} else if (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r') {
			smart_str_appendc(&out, (char) ch); i++;
		} else if ((ch >= '0' && ch <= '9') || (ch == '.' && i + 1 < n && s[i + 1] >= '0' && s[i + 1] <= '9')) {
			size_t j = i;
			while (j < n) {
				unsigned char d = (unsigned char) s[j];
				if ((d == 'e' || d == 'E') && j + 1 < n && (s[j + 1] == '+' || s[j + 1] == '-')
						&& !(j > i + 1 && s[i] == '0' && (s[i + 1] == 'x' || s[i + 1] == 'X'))) { j += 2; continue; }
				if (isalnum(d) || d == '_' || d == '.') { j++; continue; }
				break;
			}
			smart_str_appendl(&out, s + i, j - i); i = j; after_member = false;
		} else if (isalpha(ch) || ch == '_' || ch == '\\' || ch >= 0x80) {
			size_t j = i, k;
			while (j < n && (isalnum((unsigned char) s[j]) || s[j] == '_' || s[j] == '\\' || (unsigned char) s[j] >= 0x80)) j++;
			const char *rep = NULL;
			if (!after_member) {
				for (k = 0; ee_kw_from[k]; k++) {
					if (strlen(ee_kw_from[k]) == j - i && !zend_binary_strncasecmp(s + i, j - i, ee_kw_from[k], j - i, j - i)) { rep = ee_kw_to[k]; break; }
				}
			}
			if (rep) smart_str_appends(&out, rep); else smart_str_appendl(&out, s + i, j - i);
			i = j; after_member = false;
		} else {
			size_t k, len = 0;
			for (k = 0; ee_sym_from[k]; k++) {
				size_t l = strlen(ee_sym_from[k]);
				if (l <= n - i && !memcmp(s + i, ee_sym_from[k], l)) { len = l; break; }
			}
			if (len) {
				after_member = !strcmp(ee_sym_from[k], "::") || !strcmp(ee_sym_from[k], "->") || !strcmp(ee_sym_from[k], "?->");
				smart_str_appends(&out, ee_sym_to[k]); i += len;
			} else {
				/* unscrambled lexeme (e.g. `[`, `.`, or `::` / `->` when the
				 * operators factor is off): copy it; an identifier right after
				 * a literal `::` / `->` is a member name and stays literal. */
				if ((ch == ':' && i + 1 < n && s[i + 1] == ':') || (ch == '-' && i + 1 < n && s[i + 1] == '>')) {
					smart_str_appendl(&out, s + i, 2); i += 2; after_member = true;
				} else {
					smart_str_appendc(&out, (char) ch); i++; after_member = false;
				}
			}
		}
	}
	return smart_str_extract(&out);
}
/* ---- end encrypted-execution ---- */

"#);

    let anchor = "static zend_result get_default_via_ast(zval *default_value_zval, const char *default_value) {";
    let old_concat = "\"<?php \", sizeof(\"<?php \") - 1, default_value, strlen(default_value), \";\", 1);";
    if !src.contains(anchor) || !src.contains(old_concat) || src.contains("ee_translate_default") {
        warn!("  [defaults] WARNING: get_default_via_ast() not found or already patched; internal default values NOT translated");
        return;
    }
    let mut out = src.replacen(anchor, &format!("{}{}", c, anchor), 1);
    out = out.replacen("\tzend_string *code = zend_string_concat3(\n\t\t".to_string().as_str(),
        "\tzend_string *ee_dv = ee_translate_default(default_value);\n\tzend_string *code = zend_string_concat3(\n\t\t", 1);
    // the default-value source starts in INITIAL state, so with --open-tag it
    // must open with the dialect's tag (a vanilla `<?php` would be trapped)
    let open = match map.get("<?php") { Some(t) => c_str(&format!("{} ", t)), None => "\"<?php \"".to_string() };
    out = out.replacen(old_concat,
        &format!("{o}, sizeof({o}) - 1, ZSTR_VAL(ee_dv), ZSTR_LEN(ee_dv), EE_SEMI, sizeof(EE_SEMI) - 1);\n\tzend_string_release(ee_dv);", o = open), 1);
    if !out.contains("zend_string *ee_dv = ee_translate_default") {
        warn!("  [defaults] WARNING: concat site not patched");
        return;
    }
    if let Err(e) = fs::write(&path, out) {
        warn!("  [defaults] WARNING: cannot write {}: {}", path.display(), e);
        return;
    }
    eprintln!("  [defaults] internal-arginfo default values are translated into the dialect");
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

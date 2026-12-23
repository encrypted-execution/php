// Grammar (syntax) scrambling: per-dialect statement structure.
//
// Lexical scrambling renames the terminals of PHP's grammar; this module
// changes the grammar's PRODUCTIONS. For each covered construct the dialect
// picks one of a fixed set of component orders (e.g. `if` written
// body-first, condition-last), and the scrambler rewrites the matching
// alternatives of Zend/zend_language_parser.y accordingly:
//
//   * only the order of right-hand-side symbols changes; every semantic
//     action is kept verbatim except that its `$n` references are renumbered
//     to follow their symbols, so the parser builds exactly the same zend_ast
//     (the compiler, opcache and the optimizer are untouched);
//   * no token, nonterminal or rule is added or removed, so bison's token
//     numbers, zend_language_parser.h and ext/tokenizer are unchanged, and
//     rule numbers are stable (conflict reports are comparable to vanilla);
//   * the vanilla order is never one of the choices: in every dialect, every
//     covered construct written in vanilla order is a syntax error (it is
//     never silently re-interpreted);
//   * every choice is LALR(1) with PHP's own `%expect 0`; the whole choice
//     space is enumerable (`--grammar-space`) and is checked exhaustively
//     with bison (engine/tests/grammar-conflicts-test.sh).
//
// A component is a contiguous run of RHS symbols (a mid-rule action counts as
// a symbol, as in bison's own `$n` numbering). Upper-case letters are the
// movable components; `_` marks a fixed run that keeps its position. A
// variant is a string of the construct's letters; for a rule that lacks some
// of them, the variant is projected onto the letters it has.

use std::collections::BTreeMap;

pub struct Construct {
    pub name: &'static str,
    /// the rules (alternatives) rewritten together, as (letter, symbols)
    pub rules: &'static [&'static [(char, &'static str)]],
    /// the vanilla order of the letters
    pub vanilla: &'static str,
    /// the dialect choices (never the vanilla order)
    pub variants: &'static [&'static str],
}

// Letters used below:
//   K keyword, C parenthesized condition/subject, B body, H loop header,
//   P parameter list, R return type, U closure `use (...)`, E extends,
//   I implements, L case list / arm list, F finally, X operand.
pub const CONSTRUCTS: &[Construct] = &[
    Construct {
        name: "if",
        rules: &[
            &[('K', "T_IF"), ('C', "'(' expr ')'"), ('B', "statement")],
            &[('_', "if_stmt_without_else"), ('K', "T_ELSEIF"), ('C', "'(' expr ')'"), ('B', "statement")],
        ],
        vanilla: "KCB",
        // `if {..} ($c)`, `if [$c] {..}`, `if {..} [$c]`
        variants: &["KBC", "KCB[", "KBC["],
    },
    Construct {
        name: "altif",
        rules: &[
            &[('K', "T_IF"), ('C', "'(' expr ')'"), ('O', "':'"), ('B', "inner_statement_list")],
            &[('_', "alt_if_stmt_without_else"), ('K', "T_ELSEIF"), ('C', "'(' expr ')'"), ('O', "':'"),
              ('B', "inner_statement_list")],
        ],
        vanilla: "KCOB",
        // `if: ($c) ... endif;`, `if: ... ($c) endif;`
        variants: &["KOCB", "KOBC"],
    },
    Construct {
        name: "while",
        rules: &[&[('K', "T_WHILE"), ('C', "'(' expr ')'"), ('B', "while_statement")]],
        vanilla: "KCB",
        // `while {..} ($c)`, `($c) while {..}`, `while [$c] {..}`, `while {..} [$c]`
        variants: &["KBC", "CKB", "KCB[", "KBC["],
    },
    Construct {
        name: "do",
        rules: &[&[('K', "T_DO"), ('B', "statement"), ('W', "T_WHILE"), ('C', "'(' expr ')'"), ('E', "';'")]],
        vanilla: "KBWCE",
        // `do while ($c) {..};`, `do ($c) {..} while;`
        variants: &["KWCBE", "KCBWE"],
    },
    Construct {
        name: "for",
        rules: &[&[('K', "T_FOR"), ('H', "'(' for_exprs ';' for_cond_exprs ';' for_exprs ')'"), ('B', "for_statement")]],
        vanilla: "KHB",
        // `for {..} (;;)`, `(;;) for {..}`
        variants: &["KBH", "HKB"],
    },
    Construct {
        name: "foreach",
        rules: &[
            &[('K', "T_FOREACH"), ('H', "'(' expr T_AS foreach_variable ')'"), ('B', "foreach_statement")],
            &[('K', "T_FOREACH"), ('H', "'(' expr T_AS foreach_variable T_DOUBLE_ARROW foreach_variable ')'"),
              ('B', "foreach_statement")],
        ],
        vanilla: "KHB",
        // `foreach {..} ($a as $v)`, `foreach [$a as $v] {..}`
        variants: &["KBH", "KHB["],
    },
    Construct {
        name: "switch",
        rules: &[&[('K', "T_SWITCH"), ('C', "'(' expr ')'"), ('L', "switch_case_list")]],
        vanilla: "KCL",
        // `switch {..} ($c)`, `switch [$c] {..}`
        variants: &["KLC", "KCL["],
    },
    Construct {
        name: "match",
        rules: &[&[('K', "T_MATCH"), ('C', "'(' expr ')'"), ('L', "'{' match_arm_list '}'")]],
        vanilla: "KCL",
        // `match {..} ($c)`, `($c) match {..}`
        variants: &["KLC", "CKL"],
    },
    Construct {
        name: "try",
        rules: &[&[('K', "T_TRY"), ('B', "'{' inner_statement_list '}'"), ('L', "catch_list"), ('F', "finally_statement")]],
        vanilla: "KBLF",
        // `try catch..{} finally {} {..}`, `try {..} finally {} catch..{}`
        variants: &["KLFB", "KBFL"],
    },
    Construct {
        name: "catch",
        rules: &[&[('_', "catch_list"), ('K', "T_CATCH"), ('C', "'(' catch_name_list optional_variable ')'"),
                   ('B', "'{' inner_statement_list '}'")]],
        vanilla: "KCB",
        // `catch {..} (E $e)`, `catch [E $e] {..}`
        variants: &["KBC", "KCB["],
    },
    Construct {
        name: "function",
        rules: &[&[('_', "function returns_ref function_name backup_doc_comment"), ('P', "'(' parameter_list ')'"),
                   ('R', "return_type"), ('B', "backup_fn_flags '{' inner_statement_list '}' backup_fn_flags"),
                   ('!', "((zend_ast_decl *) $$)->end_lineno")]],
        vanilla: "PRB",
        // `function f {..} ($a) : int`, `function f : int [$a] {..}`
        variants: &["BPR", "RPB["],
    },
    Construct {
        name: "method",
        rules: &[&[('_', "method_modifiers function returns_ref identifier backup_doc_comment"),
                   ('P', "'(' parameter_list ')'"), ('R', "return_type"), ('B', "backup_fn_flags method_body backup_fn_flags"),
                   ('!', "((zend_ast_decl *) $$)->end_lineno")]],
        vanilla: "PRB",
        // `function m ($a) {..} : int`, `function m : int [$a] {..}`
        variants: &["PBR", "RPB["],
    },
    Construct {
        name: "closure",
        rules: &[&[('_', "function returns_ref backup_doc_comment"), ('P', "'(' parameter_list ')'"), ('U', "lexical_vars"),
                   ('R', "return_type"), ('B', "backup_fn_flags '{' inner_statement_list '}' backup_fn_flags"),
                   ('!', "((zend_ast_decl *) $$)->end_lineno")]],
        vanilla: "PURB",
        // `function use ($x) ($a) : int {..}`, `function {..} use ($x) : int [$a]`
        variants: &["UPRB", "BURP["],
    },
    Construct {
        name: "class",
        rules: &[
            &[('_', "class_modifiers T_CLASS { $<num>$ = CG(zend_lineno); } T_STRING"), ('E', "extends_from"),
              ('I', "implements_list"), ('B', "backup_doc_comment '{' class_statement_list '}'"),
              ('!', "((zend_ast_decl *) $$)->end_lineno")],
            &[('_', "T_CLASS { $<num>$ = CG(zend_lineno); } T_STRING"), ('E', "extends_from"), ('I', "implements_list"),
              ('B', "backup_doc_comment '{' class_statement_list '}'"), ('!', "((zend_ast_decl *) $$)->end_lineno")],
            &[('_', "T_INTERFACE { $<num>$ = CG(zend_lineno); } T_STRING"), ('E', "interface_extends_list"),
              ('B', "backup_doc_comment '{' class_statement_list '}'"), ('!', "((zend_ast_decl *) $$)->end_lineno")],
            &[('_', "T_ENUM { $<num>$ = CG(zend_lineno); } T_STRING enum_backing_type"), ('I', "implements_list"),
              ('B', "backup_doc_comment '{' class_statement_list '}'"), ('!', "((zend_ast_decl *) $$)->end_lineno")],
        ],
        vanilla: "EIB",
        // `class A {..} extends B implements I`, `class A {..} implements I extends B`
        // (the body is never last, so interfaces and enums are never vanilla).
        // Anonymous classes keep the vanilla order: in an expression a
        // trailing `implements A, B` would run into the expression's own
        // comma lists (`f(new class {..} implements A, $x)`).
        variants: &["BEI", "BIE"],
    },
    Construct {
        name: "return",
        rules: &[&[('K', "T_RETURN"), ('X', "optional_expr"), ('E', "';'")]],
        vanilla: "KXE",
        // `$x return;`
        variants: &["XKE"],
    },
];

// ---------------------------------------------------------------------------
// A minimal tokenizer for the rules section of a bison grammar.
// ---------------------------------------------------------------------------

#[derive(Clone, Debug, PartialEq)]
enum Tok {
    Sym(String),    // identifier, 'c' literal, %empty, %prec
    Action(String), // { ... } (balanced, C strings/chars/comments skipped)
    Colon,
    Bar,
    Semi,
}

/// Tokenize `s` (the rules section, or a spec string); returns tokens with
/// their byte ranges. Comments are skipped.
fn tokenize(s: &str) -> Result<Vec<(Tok, usize, usize)>, String> {
    let b = s.as_bytes();
    let mut i = 0;
    let mut out = Vec::new();
    while i < b.len() {
        let c = b[i];
        if c.is_ascii_whitespace() {
            i += 1;
        } else if c == b'/' && i + 1 < b.len() && b[i + 1] == b'*' {
            let end = s[i + 2..].find("*/").ok_or("unterminated comment")?;
            i = i + 2 + end + 2;
        } else if c == b'/' && i + 1 < b.len() && b[i + 1] == b'/' {
            while i < b.len() && b[i] != b'\n' { i += 1; }
        } else if c == b'{' {
            let start = i;
            let mut depth = 0usize;
            while i < b.len() {
                match b[i] {
                    b'{' => { depth += 1; i += 1; }
                    b'}' => { depth -= 1; i += 1; if depth == 0 { break; } }
                    q @ (b'"' | b'\'') => {
                        i += 1;
                        while i < b.len() && b[i] != q {
                            if b[i] == b'\\' { i += 1; }
                            i += 1;
                        }
                        i += 1;
                    }
                    b'/' if i + 1 < b.len() && b[i + 1] == b'*' => {
                        let end = s[i + 2..].find("*/").ok_or("unterminated comment in action")?;
                        i = i + 2 + end + 2;
                    }
                    _ => i += 1,
                }
            }
            if depth != 0 { return Err("unbalanced action".into()); }
            out.push((Tok::Action(s[start..i].to_string()), start, i));
        } else if c == b'\'' {
            let start = i;
            i += 1;
            while i < b.len() && b[i] != b'\'' {
                if b[i] == b'\\' { i += 1; }
                i += 1;
            }
            i += 1;
            out.push((Tok::Sym(s[start..i].to_string()), start, i));
        } else if c == b':' {
            out.push((Tok::Colon, i, i + 1)); i += 1;
        } else if c == b'|' {
            out.push((Tok::Bar, i, i + 1)); i += 1;
        } else if c == b';' {
            out.push((Tok::Semi, i, i + 1)); i += 1;
        } else if c.is_ascii_alphanumeric() || c == b'_' || c == b'%' || c == b'.' {
            let start = i;
            i += 1;
            while i < b.len() && (b[i].is_ascii_alphanumeric() || b[i] == b'_' || b[i] == b'.') { i += 1; }
            out.push((Tok::Sym(s[start..i].to_string()), start, i));
        } else {
            return Err(format!("unexpected character {:?} in grammar", c as char));
        }
    }
    Ok(out)
}

fn tok_text(t: &Tok) -> String {
    match t {
        Tok::Sym(s) | Tok::Action(s) => s.clone(),
        Tok::Colon => ":".into(),
        Tok::Bar => "|".into(),
        Tok::Semi => ";".into(),
    }
}

/// Renumber `$N` / `$<type>N` in a C action: `map[N]` is the new index.
fn renumber(action: &str, map: &BTreeMap<usize, usize>) -> Result<String, String> {
    let b = action.as_bytes();
    let mut out = String::new();
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'$' {
            let mut j = i + 1;
            if j < b.len() && b[j] == b'<' {
                while j < b.len() && b[j] != b'>' { j += 1; }
                j += 1;
            }
            let k = j;
            while j < b.len() && b[j].is_ascii_digit() { j += 1; }
            if j > k {
                let n: usize = action[k..j].parse().unwrap();
                let m = *map.get(&n).ok_or(format!("action refers to ${} outside the rule", n))?;
                out.push_str(&action[i..k]);
                out.push_str(&m.to_string());
            } else {
                out.push_str(&action[i..j]);
            }
            i = j;
        } else {
            // copy one UTF-8 char
            let ch = action[i..].chars().next().unwrap();
            out.push(ch);
            i += ch.len_utf8();
        }
    }
    Ok(out)
}

/// All `$N` references (N >= 1) in an action.
fn refs(action: &str) -> Vec<usize> {
    let b = action.as_bytes();
    let mut v = Vec::new();
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'$' {
            let mut j = i + 1;
            if j < b.len() && b[j] == b'<' {
                while j < b.len() && b[j] != b'>' { j += 1; }
                j += 1;
            }
            let k = j;
            while j < b.len() && b[j].is_ascii_digit() { j += 1; }
            if j > k { v.push(action[k..j].parse().unwrap()); }
            i = j.max(i + 1);
        } else {
            i += 1;
        }
    }
    v
}

/// Order of the movable letters of a rule under `variant` (projection).
fn project(rule: &[(char, &str)], variant: &str) -> Vec<char> {
    let have: Vec<char> = rule.iter().map(|r| r.0).filter(|&c| c != '_').collect();
    variant.chars().filter(|c| c.is_ascii_uppercase() && have.contains(c)).collect()
}

/// Rewrite one rule alternative in `y` (the whole grammar file).
fn rewrite_rule(y: &str, rule: &[(char, &str)], variant: &str) -> Result<String, String> {
    let rs = y.find("\n%%").ok_or("no %% in grammar")? + 3;
    let re = rs + y[rs..].find("\n%%").ok_or("no second %% in grammar")?;
    let toks = tokenize(&y[rs..re])?;

    // `!` is not a segment: the C lvalue of the decl's end line (below)
    let end_fix: Option<&str> = rule.iter().find(|r| r.0 == '!').map(|r| r.1);
    let rule: Vec<(char, &str)> = rule.iter().copied().filter(|r| r.0 != '!').collect();
    let rule = &rule[..];
    // the spec as a flat symbol list, each tagged with its segment
    let mut spec: Vec<(usize, Tok)> = Vec::new();
    for (si, (_, text)) in rule.iter().enumerate() {
        for (t, _, _) in tokenize(text)? {
            spec.push((si, t));
        }
    }
    let n = spec.len();
    // find: alternative start (after ':' or '|'), the symbols, then an action
    let mut found: Vec<usize> = Vec::new();
    for s in 1..toks.len() {
        if !(toks[s - 1].0 == Tok::Colon || toks[s - 1].0 == Tok::Bar) { continue; }
        if s + n >= toks.len() { continue; }
        if (0..n).all(|k| toks[s + k].0 == spec[k].1) {
            if let Tok::Action(_) = toks[s + n].0 {
                if matches!(toks.get(s + n + 1).map(|t| &t.0), Some(Tok::Bar) | Some(Tok::Semi)) {
                    found.push(s);
                }
            }
        }
    }
    if found.len() != 1 {
        let txt: Vec<String> = spec.iter().map(|(_, t)| tok_text(t)).collect();
        return Err(format!("rule `{}` found {} times (want exactly 1)", txt.join(" "), found.len()));
    }
    let s = found[0];
    let action = match &toks[s + n].0 { Tok::Action(a) => a.clone(), _ => unreachable!() };

    // new segment order: fixed segments keep their slots, movable slots are
    // filled in variant order
    let order = project(rule, variant);
    let mut it = order.iter();
    let mut seg_order: Vec<usize> = Vec::new();
    for (si, (c, _)) in rule.iter().enumerate() {
        if *c == '_' {
            seg_order.push(si);
        } else {
            let want = *it.next().unwrap();
            seg_order.push(rule.iter().position(|r| r.0 == want).unwrap());
        }
    }
    // old symbol index (1-based) -> new index
    let mut map: BTreeMap<usize, usize> = BTreeMap::new();
    let mut new_syms: Vec<(usize, Tok)> = Vec::new(); // (old index, tok)
    for &si in &seg_order {
        // `[` suffix: the condition/header/parameters (C, H, P) are bracketed instead of
        // parenthesized: its first '(' and last ')' become '[' and ']'
        let seg_syms: Vec<usize> = (0..spec.len()).filter(|&k| spec[k].0 == si).collect();
        let brackets = variant.ends_with('[') && matches!(rule[si].0, 'C' | 'H' | 'P');
        for (j, &k) in seg_syms.iter().enumerate() {
            let mut t = spec[k].1.clone();
            if brackets && j == 0 && t == Tok::Sym("'('".into()) { t = Tok::Sym("'['".into()); }
            if brackets && j + 1 == seg_syms.len() && t == Tok::Sym("')'".into()) { t = Tok::Sym("']'".into()); }
            new_syms.push((k + 1, t));
        }
    }
    // A declaration's end line is CG(zend_lineno) when the rule reduces. In
    // vanilla order the rule ends with the body's `}` and reduces without
    // reading a lookahead token, so that is the `}` line. When the body is
    // not last, capture the line right after the `}` (ee_end_lineno, an
    // empty rule reduced without lookahead) and store it in the action.
    let mut end_line_at: Option<usize> = None;
    if let Some(_) = end_fix {
        let b = rule.iter().position(|r| r.0 == 'B').ok_or("end-line fix without a B segment")?;
        if seg_order.last() != Some(&b) {
            let pos = new_syms.iter().rposition(|(oldi, _)| spec[*oldi - 1].0 == b).unwrap();
            new_syms.insert(pos + 1, (0, Tok::Sym("ee_end_lineno".into())));
            end_line_at = Some(pos + 2);
        }
    }
    for (newi, (oldi, _)) in new_syms.iter().enumerate() {
        if *oldi > 0 { map.insert(*oldi, newi + 1); }
    }
    let mut parts: Vec<String> = Vec::new();
    for (newi, (_, t)) in new_syms.iter().enumerate() {
        match t {
            Tok::Action(a) => {
                // a mid-rule action may only refer to symbols before it
                for r in refs(a) {
                    if map[&r] >= newi + 1 {
                        return Err(format!("mid-rule action {} would refer to a later symbol", a));
                    }
                }
                parts.push(renumber(a, &map)?);
            }
            other => parts.push(tok_text(other)),
        }
    }
    let mut new_action = renumber(&action, &map)?;
    if let (Some(at), Some(lv)) = (end_line_at, end_fix) {
        let body = new_action.trim_end().strip_suffix('}').ok_or("action does not end with }")?.trim_end().to_string();
        new_action = format!("{} {} = $<num>{}; }}", body, lv, at);
    }
    let start = rs + toks[s].1;
    let end = rs + toks[s + n].2;
    Ok(format!(
        "{}{} /* encrypted-execution: grammar-scrambled */\n\t\t\t{}{}",
        &y[..start], parts.join(" "), new_action, &y[end..]
    ))
}

/// Apply the dialect's grammar choices to the grammar text.
pub fn patch_grammar(y: &str, choice: &BTreeMap<String, String>) -> Result<String, String> {
    let mut y = y.to_string();
    for c in CONSTRUCTS {
        let v = match choice.get(c.name) { Some(v) => v, None => continue };
        if v == c.vanilla { continue; }
        for rule in c.rules {
            y = rewrite_rule(&y, rule, v).map_err(|e| format!("[grammar] {}: {}", c.name, e))?;
        }
    }
    if y.contains(" ee_end_lineno") {
        // the end-line capture: one empty rule (appended last, so every
        // vanilla rule keeps its number) and its type
        let decl = "%type <num> returns_ref";
        if !y.contains(decl) { return Err("[grammar] `%type <num> returns_ref` not found".into()); }
        y = y.replacen(decl, "%type <num> ee_end_lineno\n%type <num> returns_ref", 1);
        let rs = y.find("\n%%").unwrap() + 3;
        let re = rs + y[rs..].find("\n%%").ok_or("no second %%")?;
        y.insert_str(re, "\n\n/* encrypted-execution: a declaration's end line, when its body is not last */\nee_end_lineno:\n\t%empty { $$ = CG(zend_lineno); }\n;\n");
    }
    Ok(y)
}

/// The grammar-scrambled parser's syntax errors: "syntax error, unexpected X"
/// only. Vanilla PHP uses bison's verbose messages, which list up to four
/// expected tokens (", expecting ...") and name the unexpected token by its
/// vanilla grammar name (`token "if"`). In a scrambled dialect the first
/// spells out the grammar (what may follow here) and the second translates
/// the dialect (`~=~` is reported as `token "("`). `%define parse.error
/// custom` reports the unexpected token alone; a keyword, operator or
/// punctuation token is named by its text as written (the dialect's
/// spelling); names, literals, variables and end of file keep PHP's wording
/// (zend_yytnamerr, which already shows their text).
pub fn hide_error_details(y: &str) -> Result<String, String> {
    let mode = "%define parse.error verbose";
    if y.matches(mode).count() != 1 {
        return Err(format!("[grammar] `{}` not found exactly once", mode));
    }
    let decl = "static YYSIZE_T zend_yytnamerr(char*, const char*);";
    if y.matches(decl).count() != 1 {
        return Err(format!("[grammar] `{}` not found exactly once", decl));
    }
    let mut y = y.replacen(mode, "%define parse.error custom /* encrypted-execution: see yyreport_syntax_error */", 1);
    y = y.replacen(decl, &format!("{}\n{}", decl, YYSTPCPY), 1);
    y.push_str(REPORT_SYNTAX_ERROR);
    Ok(y)
}

/// bison defines yystpcpy (used by zend_yytnamerr) only for parse.error verbose
const YYSTPCPY: &str = r#"/* encrypted-execution: bison defines yystpcpy only for parse.error verbose */
static char *ee_yystpcpy(char *yydest, const char *yysrc)
{
	char *yyd = yydest;
	const char *yys = yysrc;
	while ((*yyd++ = *yys++) != '\0') {
		continue;
	}
	return yyd - 1;
}
#define yystpcpy ee_yystpcpy"#;

const REPORT_SYNTAX_ERROR: &str = r#"

/* encrypted-execution: grammar-scrambled dialect. A syntax error is
   "syntax error, unexpected X": no expected-token list (it would spell out
   this dialect's grammar), and a keyword, operator or punctuation token is
   named by its text as written, not by its vanilla name (which would
   translate the dialect's spelling). */
static int yyreport_syntax_error(const yypcontext_t *yyctx)
{
	static const char prefix[] = "syntax error, unexpected ";
	char msg[sizeof(prefix) + 200];
	char *what = msg + sizeof(prefix) - 1;
	size_t room = sizeof(msg) - (sizeof(prefix) - 1);
	yysymbol_kind_t yytok = yypcontext_token(yyctx);
	const char *sname;
	size_t n;

	if (yytok == YYSYMBOL_YYEMPTY) {
		zenderror("syntax error");
		return 0;
	}
	memcpy(msg, prefix, sizeof(prefix) - 1);
	sname = yysymbol_name(yytok);
	n = strlen(sname);
	if (strcmp(sname, "'\"'") == 0) {
		snprintf(what, room, "double-quote mark");
	} else if (sname[0] == '\'' || strcmp(sname, "amp") == 0) {
		/* keyword, operator, punctuation: the text as written */
		const char *text = (const char *) LANG_SCNG(yy_text);
		size_t len = LANG_SCNG(yy_leng);
		const char *eol = memchr(text, '\n', len);
		if (eol != NULL) {
			len = eol - text;
		}
		if (len > 30) {
			snprintf(what, room, "token \"%.*s...\"", 30, text);
		} else {
			snprintf(what, room, "token \"%.*s\"", (int) len, text);
		}
	} else if (2 * n + 3 <= 120) {
		/* zend_yytnamerr() takes the yytname[] form: the alias in double
		   quotes, with \ and " escaped (it writes at most 120 bytes) */
		char name[120];
		size_t i, j = 0;
		name[j++] = '"';
		for (i = 0; i < n; i++) {
			if (sname[i] == '"' || sname[i] == '\\') {
				name[j++] = '\\';
			}
			name[j++] = sname[i];
		}
		name[j++] = '"';
		name[j] = '\0';
		zend_yytnamerr(what, name);
	} else {
		snprintf(what, room, "token");
	}
	zenderror(msg);
	return 0;
}
"#;

/// Number of dialect choices (the product of every construct's variants).
pub fn space_size() -> u128 {
    CONSTRUCTS.iter().map(|c| c.variants.len() as u128).product()
}

/// The `idx`-th point of the choice space (mixed radix, construct order).
pub fn choice_at(mut idx: u128) -> BTreeMap<String, String> {
    let mut m = BTreeMap::new();
    for c in CONSTRUCTS {
        let k = c.variants.len() as u128;
        m.insert(c.name.to_string(), c.variants[(idx % k) as usize].to_string());
        idx /= k;
    }
    m
}

/// Parse `name=VARIANT,...` (an explicit choice, for tests); every construct
/// must be named and every variant must be one of its choices (or vanilla,
/// for experiments only).
pub fn parse_choice(s: &str) -> Result<BTreeMap<String, String>, String> {
    let mut m = BTreeMap::new();
    for part in s.split(',').filter(|p| !p.is_empty()) {
        let (k, v) = part.split_once('=').ok_or(format!("bad grammar choice '{}'", part))?;
        let c = CONSTRUCTS.iter().find(|c| c.name == k).ok_or(format!("unknown construct '{}'", k))?;
        let experiment = std::env::var("EE_GRAMMAR_EXPERIMENT").is_ok() && {
            let mut a: Vec<char> = v.trim_end_matches('[').chars().collect(); a.sort();
            let mut b: Vec<char> = c.vanilla.chars().collect(); b.sort();
            a == b
        };
        if v != c.vanilla && !c.variants.contains(&v) && !experiment {
            return Err(format!("'{}' is not a variant of {} ({:?})", v, k, c.variants));
        }
        m.insert(k.to_string(), v.to_string());
    }
    for c in CONSTRUCTS {
        if !m.contains_key(c.name) {
            return Err(format!("grammar choice misses construct '{}'", c.name));
        }
    }
    Ok(m)
}

/// The line directive the transformer emits before a moved component (and
/// after a secret open tag it moved a comment away from), so
/// every token keeps its original line (`__LINE__`, errors, backtraces):
/// `/*@line N*/` sets the scanner's line counter to N. It is a comment to
/// vanilla PHP; the dialect's scanner gets this rule (longest match beats the
/// plain `/*` comment rule).
pub fn scanner_line_directive_rule() -> Vec<String> {
    vec![
        "/* encrypted-execution: line directive (php-scrambler --grammar, --open-tag) */".into(),
        "<ST_IN_SCRIPTING>\"/*@line \"[0-9]{1,9}\"*/\" {".into(),
        "\tCG(zend_lineno) = (uint32_t) ZEND_STRTOL(yytext + 8, NULL, 10);".into(),
        "\tRETURN_OR_SKIP_TOKEN(T_COMMENT);".into(),
        "}".into(),
        "".into(),
    ]
}
